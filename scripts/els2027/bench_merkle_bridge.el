;;; bench_merkle_bridge.el --- Reproducible Emacs 31 + lispm-kernel Merkle CAS & UI jitter benchmarks -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)

(defconst els2027--script-dir
  (file-name-directory (or load-file-name buffer-file-name default-directory)))
(defconst els2027--paper-root
  (expand-file-name "../.." els2027--script-dir))
(defconst els2027--agents-root
  (expand-file-name ".." els2027--paper-root))

(setq load-path (append (list (expand-file-name "lispm-kernel/lisp" els2027--agents-root)
                              (expand-file-name "lispm-agent/lisp" els2027--agents-root)
                              (expand-file-name "lispm-ui" els2027--agents-root)
                              (expand-file-name "lispm-auth" els2027--agents-root))
                        load-path))

(require 'lispm-kernel)
(require 'lispm-kernel-exec)
(require 'lispm-kernel-plan)
(require 'lispm-algebraic-plan)
(require 'lispm-merkle)
(require 'lispm-merkle-kernel)
(require 'lispm-merkle-continuation)

(defun els2027--pct (sorted p)
  (let* ((n (length sorted))
         (idx (min (1- n) (max 0 (floor (* p (1- n)))))))
    (nth idx sorted)))

(defun els2027--summarize-ms (samples)
  (let ((s (sort (copy-sequence samples) #'<)))
    `((n . ,(length s))
      (min_ms . ,(/ (round (* 1000.0 (car s))) 1000.0))
      (p50_ms . ,(/ (round (* 1000.0 (els2027--pct s 0.50))) 1000.0))
      (p95_ms . ,(/ (round (* 1000.0 (els2027--pct s 0.95))) 1000.0))
      (max_ms . ,(/ (round (* 1000.0 (car (last s)))) 1000.0)))))

(defun els2027--wait-until (pred &optional rt limit-sec)
  (let ((deadline (+ (float-time) (or limit-sec 15.0))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.002)
      (when rt (lispm-kernel-dispatch rt)))
    (funcall pred)))

(defun els2027--run-b5-merkle (rt)
  "Compare Native SBCL Merkle CAS vs Bare Git fallback for 1 KiB, 16 KiB, 64 KiB payloads."
  (let ((rows '()))
    (dolist (kb '(1 16 64))
      (let* ((payload (list :version 1 :workflow-id (format "wf-%dkb" kb)
                            :blob (make-string (* kb 1024) ?A)))
             (ws-native (make-temp-file (format "els-b5-nat-%d-" kb) t))
             (ws-git (make-temp-file (format "els-b5-git-%d-" kb) t))
             (nat-store '()) (nat-load '()) (nat-rel '())
             (git-store '()) (git-load '()) (git-rel '()))
        (unwind-protect
            (progn
              ;; Native SBCL Merkle CAS (async API, non-blocking)
              (let ((lispm-directory (expand-file-name ".lispm" ws-native))
                    (lispm-merkle-backend 'kernel))
                (make-directory lispm-directory t)
                (dotimes (i 20)
                  (let ((cid (format "c-%d" i))
                        (done nil)
                        (t0 (float-time)))
                    (lispm-merkle-continuation-store-async
                     ws-native "bench" cid payload
                     (lambda (st _oid)
                       (unless (eq st 'success) (error "native store failed: %S" st))
                       (setq done t)))
                    (unless (els2027--wait-until (lambda () done) rt 10.0)
                      (error "native store timeout"))
                    (push (* 1000.0 (- (float-time) t0)) nat-store)
                    (setq done nil t0 (float-time))
                    (lispm-merkle-continuation-load-async
                     ws-native "bench" cid
                     (lambda (st val)
                       (unless (and (eq st 'success) (equal val payload))
                         (error "native load failed or payload mismatch: %S" st))
                       (setq done t)))
                    (unless (els2027--wait-until (lambda () done) rt 10.0)
                      (error "native load timeout"))
                    (push (* 1000.0 (- (float-time) t0)) nat-load)
                    (setq done nil t0 (float-time))
                    (lispm-merkle-continuation-release-async
                     ws-native "bench" cid
                     (lambda (st val)
                       (unless (and (eq st 'success) val)
                         (error "native release failed or did not delete: %S %S" st val))
                       (setq done t)))
                    (unless (els2027--wait-until (lambda () done) rt 10.0)
                      (error "native release timeout"))
                    (push (* 1000.0 (- (float-time) t0)) nat-rel))))
              ;; Bare Git fallback
              (let ((lispm-directory (expand-file-name ".lispm" ws-git))
                    (lispm-merkle-backend 'git))
                (make-directory lispm-directory t)
                (dotimes (i 20)
                  (let ((cid (format "c-%d" i))
                        (t0 (float-time)))
                    (lispm-merkle-continuation-store ws-git "bench" cid payload)
                    (push (* 1000.0 (- (float-time) t0)) git-store)
                    (setq t0 (float-time))
                    (let ((v (lispm-merkle-continuation-load ws-git "bench" cid)))
                      (unless (equal v payload) (error "git load failed or payload mismatch")))
                    (push (* 1000.0 (- (float-time) t0)) git-load)
                    (setq t0 (float-time))
                    (unless (lispm-merkle-continuation-release ws-git "bench" cid)
                      (error "git release did not delete ref"))
                    (push (* 1000.0 (- (float-time) t0)) git-rel))))
              (push `((payload_kb . ,kb)
                      (native_store . ,(els2027--summarize-ms nat-store))
                      (native_load . ,(els2027--summarize-ms nat-load))
                      (native_release . ,(els2027--summarize-ms nat-rel))
                      (git_store . ,(els2027--summarize-ms git-store))
                      (git_load . ,(els2027--summarize-ms git-load))
                      (git_release . ,(els2027--summarize-ms git-rel)))
                    rows))
          (ignore-errors (delete-directory ws-native t))
          (ignore-errors (delete-directory ws-git t)))))
    (nreverse rows)))

(defun els2027--start-kernel (key-file)
  "Start a fresh `lispm-kernel' subprocess configured with persistent KEY-FILE."
  (let* ((process-environment (cons (format "LISPM_KERNEL_CONT_KEY_FILE=%s" key-file)
                                    process-environment))
         (lispm-kernel-experimental-plan t)
         (rt (lispm-kernel-start
              (expand-file-name "lispm-kernel/build/lispm-kernel" els2027--agents-root))))
    (setq lispm-kernel-exec-runtime-function (lambda (&optional _dir) rt))
    (unless (els2027--wait-until
             (lambda () (and (lispm-kernel-live-p rt)
                             (lispm-kernel-runtime-hello rt)))
             rt 15.0)
      (ignore-errors (lispm-kernel-stop rt))
      (error "lispm-kernel failed to start"))
    rt))

(defun els2027--run-b6-durability (key-file)
  "End-to-end cross-restart durability: suspend -> export -> store -> restart kernel -> load -> cold resume -> release."
  (let* ((ws (make-temp-file "els-b6-dur-" t))
         (sample (expand-file-name "sample.txt" ws))
         (lispm-directory (expand-file-name ".lispm" ws))
         (lispm-merkle-backend 'kernel)
         (export-ms '()) (store-ms '()) (restart-ms '())
         (load-ms '()) (cold-resume-ms '()) (snap-bytes 0)
         (passed 0)
         (rt (els2027--start-kernel key-file)))
    (unwind-protect
        (progn
          (make-directory lispm-directory t)
          (with-temp-file sample (insert "hello els 2027 durable\n"))
          (dotimes (i 10)
            (let* ((cid (format "dur-%d" i))
                   (expected (format "answer-%d" i))
                   (plan `(:seq
                           (:perform :read-file :id "r1" :path ,sample)
                           (:perform :llm-complete :id "ask" :prompt "summarize")
                           (:call :echo :id "from-prefix" :value (:ref "r1"))
                           (:call :echo :id "final" :value (:ref "ask"))))
                   (handle nil) (snap nil) (loaded nil) (resumed nil) (done nil) (t0 0.0))
              ;; 1. Run plan until suspension on rt
              (lispm-kernel-plan-run
               rt plan :root ws :sandbox :interactive :allow-suspend t
               :consistency :snapshot :use-cache nil
               :on-result (lambda (st pl)
                            (unless (and (eq st 'success) (eq (plist-get pl :status) :suspended))
                              (error "b6a run %d failed: %S %S" i st pl))
                            (setq handle (plist-get pl :handle) done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a run %d timeout" i))
              ;; 2. Export real HMAC-authenticated snapshot-v1
              (setq done nil t0 (float-time))
              (lispm-kernel-plan-export
               rt handle
               :on-result (lambda (st pl)
                            (unless (and (eq st 'success) (plist-get pl :snapshot-v1) (plist-get pl :mac))
                              (error "b6a export %d failed: %S %S" i st pl))
                            (setq snap pl done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a export %d timeout" i))
              (push (* 1000.0 (- (float-time) t0)) export-ms)
              (setq snap-bytes (length (prin1-to-string snap)))
              ;; 3. Store real snapshot in native Merkle CAS
              (setq done nil t0 (float-time))
              (lispm-merkle-continuation-store-async
               ws "durability" cid snap
               (lambda (st oid)
                 (unless (and (eq st 'success) (stringp oid))
                   (error "b6a store %d failed: %S %S" i st oid))
                 (setq done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a store %d timeout" i))
              (push (* 1000.0 (- (float-time) t0)) store-ms)
              ;; 4. Kill kernel process and start a brand-new SBCL kernel process
              (setq t0 (float-time))
              (lispm-kernel-stop rt)
              (setq rt (els2027--start-kernel key-file))
              (push (* 1000.0 (- (float-time) t0)) restart-ms)
              ;; 5. Load snapshot from Merkle CAS on fresh kernel
              (setq done nil t0 (float-time))
              (lispm-merkle-continuation-load-async
               ws "durability" cid
               (lambda (st val)
                 (unless (and (eq st 'success) (plist-get val :snapshot-v1) (plist-get val :mac))
                   (error "b6a load %d failed: %S" i st))
                 (setq loaded val done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a load %d timeout" i))
              (push (* 1000.0 (- (float-time) t0)) load-ms)
              ;; 6. Cold-resume loaded snapshot on fresh kernel & verify output
              (setq done nil t0 (float-time))
              (lispm-kernel-plan-resume
               rt :snapshot loaded :root ws :sandbox :interactive
               :consistency :snapshot :use-cache nil
               :resolutions (list (list :id "ask" :value expected))
               :on-result (lambda (st pl)
                            (unless (and (eq st 'success) (eq (plist-get pl :status) :completed))
                              (error "b6a cold resume %d failed: %S %S" i st pl))
                            (setq resumed pl done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a cold resume %d timeout" i))
              (push (* 1000.0 (- (float-time) t0)) cold-resume-ms)
              (let* ((results (plist-get resumed :results))
                     (prefix-entry (cl-find "from-prefix" results :key (lambda (e) (plist-get e :id)) :test #'equal))
                     (final-entry (cl-find "final" results :key (lambda (e) (plist-get e :id)) :test #'equal))
                     (prefix-val (plist-get prefix-entry :value))
                     (final-val (plist-get final-entry :value)))
                (unless (equal prefix-val "hello els 2027 durable")
                  (error "b6a restored prefix mismatch: got %S" prefix-val))
                (unless (equal final-val expected)
                  (error "b6a output mismatch: expected %S got %S" expected final-val)))
              ;; 7. Release persisted Merkle ref and assert deletion
              (setq done nil)
              (lispm-merkle-continuation-release-async
               ws "durability" cid
               (lambda (st val)
                 (unless (and (eq st 'success) val)
                   (error "b6a release %d failed or did not delete: %S %S" i st val))
                 (setq done t)))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6a release %d timeout" i))
              (setq passed (1+ passed))))
          `((cycles . 10)
            (passed . ,passed)
            (snapshot_bytes . ,snap-bytes)
            (export . ,(els2027--summarize-ms export-ms))
            (store . ,(els2027--summarize-ms store-ms))
            (kernel_restart . ,(els2027--summarize-ms restart-ms))
            (load . ,(els2027--summarize-ms load-ms))
            (cold_resume . ,(els2027--summarize-ms cold-resume-ms))))
      (when rt (ignore-errors (lispm-kernel-stop rt)))
      (ignore-errors (delete-directory ws t)))))

(defun els2027--run-b6-ui-jitter (rt)
  "Measure Emacs event-loop timer jitter during 20 real async suspend + export + Merkle persist + resume + release cycles."
  (let* ((ws (make-temp-file "els-b6-jit-" t))
         (sample (expand-file-name "sample.txt" ws))
         (lispm-directory (expand-file-name ".lispm" ws))
         (lispm-merkle-backend 'kernel)
         (cycle-ms '())
         (snap-bytes 0)
         (max-stall-ms 0.0)
         (last-tick (float-time))
         (timer nil))
    (unwind-protect
        (progn
          (make-directory lispm-directory t)
          (with-temp-file sample (insert "hello els 2027\n"))
          (setq timer (run-at-time 0.005 0.005
                                   (lambda ()
                                     (let* ((now (float-time))
                                            (dt (* 1000.0 (- now last-tick))))
                                       (setq last-tick now)
                                       (when (> dt max-stall-ms)
                                         (setq max-stall-ms dt))))))
          (dotimes (i 20)
            (let* ((cid (format "k-%d" i))
                   (done nil)
                   (t0 (float-time))
                   (plan `(:seq
                           (:perform :read-file :id "r1" :path ,sample)
                           (:perform :llm-complete :id "ask" :prompt "summarize")
                           (:call :echo :id "from-prefix" :value (:ref "r1"))
                           (:call :echo :id "final" :value (:ref "ask")))))
              (lispm-kernel-plan-run
               rt plan :root ws :sandbox :interactive :allow-suspend t
               :consistency :snapshot :use-cache nil
               :on-result
               (lambda (st pl)
                 (unless (and (eq st 'success) (eq (plist-get pl :status) :suspended))
                   (error "b6b run %d failed: %S %S" i st pl))
                 (let ((handle (plist-get pl :handle)))
                   (lispm-kernel-plan-export
                    rt handle
                    :on-result
                    (lambda (est snap)
                      (unless (and (eq est 'success) (plist-get snap :snapshot-v1) (plist-get snap :mac))
                        (error "b6b export %d failed: %S" i est))
                      (setq snap-bytes (length (prin1-to-string snap)))
                      (lispm-merkle-continuation-store-async
                       ws "jitter" cid snap
                       (lambda (sst oid)
                         (unless (and (eq sst 'success) (stringp oid))
                           (error "b6b store %d failed: %S" i sst))
                         (lispm-kernel-plan-resume
                          rt :handle handle :root ws :sandbox :interactive
                          :consistency :snapshot :use-cache nil
                          :resolutions (list (list :id "ask" :value "ok"))
                          :on-result
                          (lambda (rst rpl)
                            (unless (and (eq rst 'success) (eq (plist-get rpl :status) :completed))
                              (error "b6b resume %d failed: %S %S" i rst rpl))
                            (lispm-merkle-continuation-release-async
                             ws "jitter" cid
                             (lambda (lst _v)
                               (unless (eq lst 'success)
                                 (error "b6b release %d failed: %S" i lst))
                               (setq done t))))))))))))
              (unless (els2027--wait-until (lambda () done) rt 10.0)
                (error "b6b cycle %d timed out" i))
              (push (* 1000.0 (- (float-time) t0)) cycle-ms)))
          `((cycles . 20)
            (snapshot_bytes . ,snap-bytes)
            (cycle_latency . ,(els2027--summarize-ms cycle-ms))
            (max_timer_interval_ms . ,(/ (round (* 1000.0 max-stall-ms)) 1000.0))))
      (when timer (cancel-timer timer))
      (ignore-errors (delete-directory ws t)))))

(let* ((key-dir (make-temp-file "els-key-" t))
       (key-file (expand-file-name "cont.key" key-dir))
       (rt (els2027--start-kernel key-file))
       (out-path (expand-file-name "data/els2027/merkle-bridge-bench.json" els2027--paper-root)))
  (unwind-protect
      (let* ((b5 (els2027--run-b5-merkle rt))
             (b6-jit (els2027--run-b6-ui-jitter rt))
             (_ (lispm-kernel-stop rt))
             (_ (setq rt nil))
             (b6-dur (els2027--run-b6-durability key-file))
             (data `((emacs_version . ,emacs-version)
                     (b5_merkle_persistence . ,b5)
                     (b6_ui_event_loop . ,b6-jit)
                     (b6_cross_restart_durability . ,b6-dur))))
        (make-directory (file-name-directory out-path) t)
        (with-temp-file out-path
          (insert (json-encode data) "\n"))
        (message "Wrote %s" out-path))
    (when rt (ignore-errors (lispm-kernel-stop rt)))
    (ignore-errors (delete-directory key-dir t))))
