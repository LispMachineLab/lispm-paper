;;; bench_exec_search.el --- Measure subprocess & search offload responsiveness -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'json)

(defconst lispm-paper-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst lispm-paper-agents-root
  (file-name-directory (directory-file-name lispm-paper-root)))

(add-to-list 'load-path (expand-file-name "lispm-kernel/lisp" lispm-paper-agents-root))
(add-to-list 'load-path (expand-file-name "lisp_machine/lisp" lispm-paper-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-ui" lispm-paper-agents-root))

(require 'lispm-kernel)
(require 'lispm-kernel-exec)

(defvar lp-bench--samples nil)
(defvar lp-bench--timer nil)
(defconst lp-bench--interval 0.002)

(defun lp-bench--pct (values q)
  (if (null values)
      0.0
    (let* ((sorted (sort (copy-sequence values) #'<))
           (idx (min (1- (length sorted)) (floor (* q (length sorted))))))
      (nth idx sorted))))

(defun lp-bench--median (values)
  (lp-bench--pct values 0.5))

(defun lp-bench--measure (fn)
  (garbage-collect)
  (setq lp-bench--samples nil)
  (let ((last (float-time))
        (t0 (float-time))
        (gcs0 gcs-done)
        (gct0 gc-elapsed)
        res t1 gcs1 gct1)
    (setq lp-bench--timer
          (run-at-time lp-bench--interval lp-bench--interval
                       (lambda ()
                         (let ((now (float-time)))
                           (push (max 0.0 (* 1000.0 (- now last lp-bench--interval)))
                                 lp-bench--samples)
                           (setq last now)))))
    (unwind-protect
        (setq res (funcall fn)
              t1 (float-time)
              gcs1 (- gcs-done gcs0)
              gct1 (* 1000.0 (- gc-elapsed gct0)))
      (sleep-for 0.01)
      (when lp-bench--timer
        (cancel-timer lp-bench--timer)
        (setq lp-bench--timer nil)))
    (let ((samples (nreverse lp-bench--samples)))
      (list :elapsed_ms (* 1000.0 (- t1 t0))
            :p50_ms (lp-bench--pct samples 0.50)
            :p95_ms (lp-bench--pct samples 0.95)
            :p99_ms (lp-bench--pct samples 0.99)
            :max_ms (if samples (apply #'max samples) 0.0)
            :gcs gcs1
            :gc_ms gct1
            :result res))))

(defun lp-bench--collect-el-files ()
  (let ((dirs (list (expand-file-name "lisp_machine/lisp" lispm-paper-agents-root)
                    (expand-file-name "lispm-ui" lispm-paper-agents-root)
                    (expand-file-name "lispm-desktop/lisp" lispm-paper-agents-root)))
        (files nil))
    (dolist (d dirs)
      (when (file-directory-p d)
        (dolist (f (directory-files d t "\\.el\\'"))
          (when (file-regular-p f)
            (push f files)))))
    (nreverse files)))

(defun lp-bench--elisp-search-sync (files pattern)
  "Search FILES synchronously in a scratch buffer (baseline blocking search)."
  (let ((matches 0)
        (case-fold-search nil))
    (with-temp-buffer
      (dolist (f files)
        (erase-buffer)
        (insert-file-contents f)
        (goto-char (point-min))
        (while (re-search-forward pattern nil t)
          (cl-incf matches))))
    matches))

(defun lp-bench--kernel-search (runtime files rg-pattern open-files)
  "Search FILES via lispm-kernel `search-files', reading OPEN-FILES in Emacs."
  (let ((done nil)
        (value nil)
        (deadline (+ (float-time) 30.0)))
    (lispm-kernel-submit
     runtime 'search-files
     (list :files files
           :pattern rg-pattern
           :case-fold nil
           :open-files open-files
           :max-file-size (* 4 1024 1024)
           :max-matches 10000)
     :owner 10 :generation 1
     :on-result (lambda (kind val)
                  (when (eq kind 'success)
                    (setq value val done t))
                  (when (memq kind '(failed cancelled rejected timeout lost))
                    (error "Kernel search failed: %S %S" kind val))))
    (while (and (not done) (< (float-time) deadline))
      (accept-process-output nil 0.001)
      (lispm-kernel-dispatch runtime))
    (unless done (error "Kernel search timed out"))
    (let ((total 0)
          (open-returned 0))
      (dolist (item (plist-get value :items))
        (if (plist-get item :open)
            (cl-incf open-returned)
          (setq total (+ total (length (plist-get item :matches))))))
      (list :matches total :open_delegated open-returned))))

(defun lp-bench--summarize-runs (runs)
  (list :elapsed_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :elapsed_ms)) runs))
        :p50_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :p50_ms)) runs))
        :p95_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :p95_ms)) runs))
        :p99_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :p99_ms)) runs))
        :max_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :max_ms)) runs))
        :gcs (lp-bench--median (mapcar (lambda (r) (plist-get r :gcs)) runs))
        :gc_ms (lp-bench--median (mapcar (lambda (r) (plist-get r :gc_ms)) runs))))

(let* ((kernel-bin (expand-file-name "data/bin/lispm-kernel" lispm-paper-root))
       (_ (unless (file-executable-p kernel-bin)
            (error "Missing kernel binary at %s; run scripts/run_session_benchmarks.py first" kernel-bin)))
       (runtime (lispm-kernel-start kernel-bin))
       (git-bin (executable-find "git"))
       (repo-dir (expand-file-name "lisp_machine" lispm-paper-agents-root))
       (el-files (lp-bench--collect-el-files))
       (total-bytes (cl-loop for f in el-files sum (file-attribute-size (file-attributes f)))))
  (unwind-protect
      (progn
        ;; Warmup kernel ping
        (let ((ready nil))
          (lispm-kernel-ping runtime (lambda (&rest _) (setq ready t)) 'warmup)
          (while (not ready)
            (accept-process-output nil 0.001)
            (lispm-kernel-dispatch runtime)))

        ;; Benchmark A: 32 subprocess invocations (`git rev-parse HEAD`)
        ;; 1. Synchronous `call-process' (blocks Emacs main thread)
        ;; 2. Emacs async `lispm-kernel-exec-locally' (`make-process' fork in Emacs)
        ;; 3. Offloaded `lispm-kernel-exec' (unbatched per-call `process-environment')
        ;; 4. Offloaded `lispm-kernel-submit' (`exec' with turn-cached environment snapshot)
        (let (sync-exec-runs local-async-runs kernel-exec-runs kernel-cached-env-runs elisp-search-runs kernel-search-runs
              (cached-env (lispm-kernel-exec--environment (file-name-as-directory repo-dir)))
              (local-cwd (directory-file-name repo-dir)))
          (dotimes (_ 4)
            (push (lp-bench--measure
                   (lambda ()
                     (let ((default-directory (file-name-as-directory repo-dir)))
                       (dotimes (_ 32)
                         (with-temp-buffer
                           (call-process git-bin nil t nil "rev-parse" "HEAD"))))
                     32))
                  sync-exec-runs)
            (push (lp-bench--measure
                   (lambda ()
                     (let ((default-directory (file-name-as-directory repo-dir))
                           (remaining 32)
                           (deadline (+ (float-time) 30.0)))
                       (dotimes (_ 32)
                         (lispm-kernel-exec-locally
                          "git" '("rev-parse" "HEAD")
                          (lambda (exit _out err)
                            (unless (eql exit 0)
                              (error "local git failed: %S %S" exit err))
                            (cl-decf remaining))))
                       (while (and (> remaining 0) (< (float-time) deadline))
                         (accept-process-output nil 0.001))
                       (unless (= remaining 0) (error "local async batch timed out"))
                       32)))
                  local-async-runs)
            (push (lp-bench--measure
                   (lambda ()
                     (let ((default-directory (file-name-as-directory repo-dir))
                           (lispm-kernel-exec-runtime-function (lambda (&optional _) runtime))
                           (remaining 32)
                           (deadline (+ (float-time) 30.0)))
                       (dotimes (_ 32)
                         (lispm-kernel-exec
                          "git" '("rev-parse" "HEAD")
                          (lambda (exit _out err)
                            (unless (eql exit 0)
                              (error "kernel git failed: %S %S" exit err))
                            (cl-decf remaining))))
                       (while (and (> remaining 0) (< (float-time) deadline))
                         (accept-process-output nil 0.001)
                         (lispm-kernel-dispatch runtime))
                       (unless (= remaining 0) (error "exec batch timed out"))
                       32)))
                  kernel-exec-runs)
            (push (lp-bench--measure
                   (lambda ()
                     (let ((remaining 32)
                           (deadline (+ (float-time) 30.0)))
                       (dotimes (_ 32)
                         (lispm-kernel-submit
                          runtime 'exec
                          (list :program git-bin :args '("rev-parse" "HEAD")
                                :cwd local-cwd :env cached-env :env-inherit t)
                          :owner 4 :generation 0
                          :on-result (lambda (kind _val)
                                       (when (eq kind 'success)
                                         (cl-decf remaining))
                                       (when (memq kind '(failed rejected timeout lost))
                                         (error "cached-env exec failed: %S" kind)))))
                       (while (and (> remaining 0) (< (float-time) deadline))
                         (accept-process-output nil 0.001)
                         (lispm-kernel-dispatch runtime))
                       (unless (= remaining 0) (error "cached-env exec timed out"))
                       32)))
                  kernel-cached-env-runs)
            ;; Benchmark B: Regex search across all LispM Elisp files
            (push (lp-bench--measure
                   (lambda ()
                     (lp-bench--elisp-search-sync el-files "(defun lispm-[a-z0-9-]+")))
                  elisp-search-runs)
            (push (lp-bench--measure
                   (lambda ()
                     (lp-bench--kernel-search runtime el-files "\\(defun lispm-[a-z0-9-]+"
                                              (seq-take el-files 3))))
                  kernel-search-runs))

          (let ((report
                 `((corpus . ((file_count . ,(length el-files))
                              (total_bytes . ,total-bytes)))
                   (exec_32_git . ((sync_call_process . ,(lp-bench--summarize-runs sync-exec-runs))
                                   (emacs_make_process . ,(lp-bench--summarize-runs local-async-runs))
                                   (kernel_csp_exec . ,(lp-bench--summarize-runs kernel-exec-runs))
                                   (kernel_csp_exec_minimal_env . ,(lp-bench--summarize-runs
                                                                    (let (min-runs)
                                                                      (dotimes (_ 4)
                                                                        (push (lp-bench--measure
                                                                               (lambda ()
                                                                                 (let ((remaining 32)
                                                                                       (deadline (+ (float-time) 30.0)))
                                                                                   (dotimes (_ 32)
                                                                                     (lispm-kernel-submit
                                                                                      runtime 'exec
                                                                                      (list :program git-bin :args '("rev-parse" "HEAD")
                                                                                            :cwd local-cwd :env nil :env-inherit t)
                                                                                      :owner 4 :generation 0
                                                                                      :on-result (lambda (kind _val)
                                                                                                   (when (eq kind 'success) (cl-decf remaining))
                                                                                                   (when (memq kind '(failed rejected timeout lost))
                                                                                                     (error "min-env exec failed: %S" kind)))))
                                                                                   (while (and (> remaining 0) (< (float-time) deadline))
                                                                                     (accept-process-output nil 0.001)
                                                                                     (lispm-kernel-dispatch runtime))
                                                                                   32)))
                                                                              min-runs))
                                                                      min-runs)))))
                   (search_corpus . ((elisp_sync . ,(lp-bench--summarize-runs elisp-search-runs))
                                     (kernel_parallel . ,(lp-bench--summarize-runs kernel-search-runs))
                                     (sample_kernel_result . ,(plist-get (car kernel-search-runs) :result))
                                     (sample_elisp_matches . ,(plist-get (car elisp-search-runs) :result)))))))
            (with-temp-file (expand-file-name "data/exec-search-bench.json" lispm-paper-root)
              (insert (json-encode report) "\n"))
            (princ (format "Wrote data/exec-search-bench.json (%d files, %d bytes)\n"
                           (length el-files) total-bytes)))))
    (lispm-kernel-stop runtime)))
