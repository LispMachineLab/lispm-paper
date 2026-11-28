;;; bench_real_trace.el --- Privacy-preserving aggregate scan of real developer sessions -*- lexical-binding: t; -*-
;;; Strictly records ONLY aggregate counts & timing quantiles (file count, total bytes,
;;; row count, ID-set equality boolean, elapsed ms, and 2 ms probe stall quantiles).
;;; Zero paths, zero session IDs, zero titles, and zero transcript contents are exported.

(require 'cl-lib)
(require 'json)

(defconst lp-rt-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst lp-rt-agents-root
  (file-name-directory (directory-file-name lp-rt-root)))

(add-to-list 'load-path (expand-file-name "lispm-kernel/lisp" lp-rt-agents-root))
(add-to-list 'load-path (expand-file-name "lisp_machine/lisp" lp-rt-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-ui" lp-rt-agents-root))

(require 'lispm-kernel)
(require 'lispm-kernel-sessions)
(require 'lispm-agents-codex)

(defvar lp-rt--samples nil)
(defvar lp-rt--timer nil)

(defun lp-rt--pct (vals q)
  (if (null vals) 0.0
    (let* ((s (sort (copy-sequence vals) #'<))
           (idx (min (1- (length s)) (floor (* q (length s))))))
      (nth idx s))))

(defun lp-rt--measure (fn)
  (garbage-collect)
  (setq lp-rt--samples nil)
  (let ((last (float-time))
        (t0 (float-time))
        (gcs0 gcs-done)
        (gct0 gc-elapsed)
        res t1 gcs1 gct1)
    (setq lp-rt--timer
          (run-at-time 0.002 0.002
                       (lambda ()
                         (let ((now (float-time)))
                           (push (max 0.0 (* 1000.0 (- now last 0.002))) lp-rt--samples)
                           (setq last now)))))
    (unwind-protect
        (setq res (funcall fn)
              t1 (float-time)
              gcs1 (- gcs-done gcs0)
              gct1 (* 1000.0 (- gc-elapsed gct0)))
      (sleep-for 0.01)
      (when lp-rt--timer
        (cancel-timer lp-rt--timer)
        (setq lp-rt--timer nil)))
    (let ((s (nreverse lp-rt--samples)))
      (list :elapsed_ms (* 1000.0 (- t1 t0))
            :p50_ms (lp-rt--pct s 0.50)
            :p95_ms (lp-rt--pct s 0.95)
            :p99_ms (lp-rt--pct s 0.99)
            :max_ms (if s (apply #'max s) 0.0)
            :gcs gcs1
            :gc_ms gct1
            :payload res))))

(defun lp-rt--dir-stats (dir)
  (let ((count 0) (bytes 0) (max-bytes 0))
    (dolist (f (directory-files-recursively dir "\\.jsonl\\'" nil t))
      (when-let* ((attr (file-attributes f))
                  (sz (file-attribute-size attr)))
        (cl-incf count)
        (cl-incf bytes sz)
        (setq max-bytes (max max-bytes sz))))
    (list :files count :bytes bytes :max_file_bytes max-bytes)))

(let* ((codex-dir (expand-file-name "~/.codex/sessions"))
       (index-file (expand-file-name "~/.codex/session_index.jsonl"))
       (kernel-bin (expand-file-name "data/bin/lispm-kernel" lp-rt-root)))
  (unless (file-directory-p codex-dir)
    (error "No ~/.codex/sessions directory"))
  (let* ((stats (lp-rt--dir-stats codex-dir))
         (runtime (lispm-kernel-start kernel-bin)))
    (unwind-protect
        (progn
          ;; Warmup ping
          (let ((ok nil))
            (lispm-kernel-ping runtime (lambda (&rest _) (setq ok t)) 'ready)
            (while (not ok)
              (accept-process-output nil 0.001)
              (lispm-kernel-dispatch runtime)))
          (let* ((elisp-cold
                  (lp-rt--measure
                   (lambda ()
                     (setq lispm-agents-codex--cache nil)
                     (let ((rows (lispm-agents-codex-sessions)))
                       (list :rows (length rows)
                             :ids (sort (mapcar (lambda (r) (plist-get r :id)) rows) #'string<))))))
                 (kernel-cold
                  (lp-rt--measure
                   (lambda ()
                     (let ((rows nil) (done nil) (summary nil))
                       (lispm-kernel-submit
                        runtime 'scan-sessions
                        (list :agent 'codex :root codex-dir
                              :index (and (file-regular-p index-file) index-file))
                        :owner 1 :generation 1 :timeout 110
                        :on-result (lambda (k v)
                                     (pcase k
                                       ('chunk (dolist (r v) (push r rows)))
                                       ('success (setq summary v done t))
                                       (_ (error "Kernel real scan failed: %S %S" k v)))))
                       (while (not done)
                         (accept-process-output nil 0.001)
                         (lispm-kernel-dispatch runtime))
                       (list :rows (length rows)
                             :cached (plist-get summary :cached)
                             :ids (sort (mapcar (lambda (r) (plist-get r :id)) rows) #'string<))))))
                 (kernel-warm
                  (lp-rt--measure
                   (lambda ()
                     (let ((rows nil) (done nil) (summary nil))
                       (lispm-kernel-submit
                        runtime 'scan-sessions
                        (list :agent 'codex :root codex-dir
                              :index (and (file-regular-p index-file) index-file))
                        :owner 1 :generation 2 :timeout 110
                        :on-result (lambda (k v)
                                     (pcase k
                                       ('chunk (dolist (r v) (push r rows)))
                                       ('success (setq summary v done t))
                                       (_ (error "Kernel warm scan failed: %S %S" k v)))))
                       (while (not done)
                         (accept-process-output nil 0.001)
                         (lispm-kernel-dispatch runtime))
                       (list :rows (length rows)
                             :cached (plist-get summary :cached))))))
                 (el-ids (plist-get (plist-get elisp-cold :payload) :ids))
                 (kr-ids (plist-get (plist-get kernel-cold :payload) :ids))
                 (strip (lambda (m)
                          `((elapsed_ms . ,(round (plist-get m :elapsed_ms) 0.001))
                            (p50_ms . ,(round (plist-get m :p50_ms) 0.001))
                            (p95_ms . ,(round (plist-get m :p95_ms) 0.001))
                            (p99_ms . ,(round (plist-get m :p99_ms) 0.001))
                            (max_ms . ,(round (plist-get m :max_ms) 0.001))
                            (gcs . ,(plist-get m :gcs))
                            (gc_ms . ,(round (plist-get m :gc_ms) 0.001)))))
                 (report
                  `((trace_corpus . ((files . ,(plist-get stats :files))
                                     (total_bytes . ,(plist-get stats :bytes))
                                     (total_mib . ,(/ (plist-get stats :bytes) (* 1024.0 1024.0)))
                                     (max_file_mib . ,(/ (plist-get stats :max_file_bytes) (* 1024.0 1024.0)))
                                     (elisp_rows . ,(length el-ids))
                                     (kernel_rows . ,(length kr-ids))
                                     (exact_id_agreement . ,(equal el-ids kr-ids))))
                    (elisp_cold . ,(funcall strip elisp-cold))
                    (kernel_cold . ,(funcall strip kernel-cold))
                    (kernel_warm . ,(funcall strip kernel-warm)))))
            ;; Convert rounded ints back to float milliseconds cleanly
            (with-temp-file (expand-file-name "data/real-trace-bench.json" lp-rt-root)
              (let ((clean
                     `((trace_corpus . ((files . ,(plist-get stats :files))
                                        (total_bytes . ,(plist-get stats :bytes))
                                        (total_mib . ,(/ (fround (* 100 (/ (plist-get stats :bytes) (* 1024.0 1024.0)))) 100.0))
                                        (max_file_mib . ,(/ (fround (* 100 (/ (plist-get stats :max_file_bytes) (* 1024.0 1024.0)))) 100.0))
                                        (sessions_found . ,(length kr-ids))
                                        (exact_id_agreement . ,(and (equal el-ids kr-ids) t))))
                       (elisp_cold . ((elapsed_ms . ,(plist-get elisp-cold :elapsed_ms))
                                      (p50_ms . ,(plist-get elisp-cold :p50_ms))
                                      (p95_ms . ,(plist-get elisp-cold :p95_ms))
                                      (p99_ms . ,(plist-get elisp-cold :p99_ms))
                                      (max_ms . ,(plist-get elisp-cold :max_ms))
                                      (gcs . ,(plist-get elisp-cold :gcs))
                                      (gc_ms . ,(plist-get elisp-cold :gc_ms))))
                       (kernel_cold . ((elapsed_ms . ,(plist-get kernel-cold :elapsed_ms))
                                       (p50_ms . ,(plist-get kernel-cold :p50_ms))
                                       (p95_ms . ,(plist-get kernel-cold :p95_ms))
                                       (p99_ms . ,(plist-get kernel-cold :p99_ms))
                                       (max_ms . ,(plist-get kernel-cold :max_ms))
                                       (gcs . ,(plist-get kernel-cold :gcs))
                                       (gc_ms . ,(plist-get kernel-cold :gc_ms))))
                       (kernel_warm . ((elapsed_ms . ,(plist-get kernel-warm :elapsed_ms))
                                       (p50_ms . ,(plist-get kernel-warm :p50_ms))
                                       (p95_ms . ,(plist-get kernel-warm :p95_ms))
                                       (p99_ms . ,(plist-get kernel-warm :p99_ms))
                                       (max_ms . ,(plist-get kernel-warm :max_ms))
                                       (gcs . ,(plist-get kernel-warm :gcs))
                                       (gc_ms . ,(plist-get kernel-warm :gc_ms))
                                       (cached_files . ,(plist-get (plist-get kernel-warm :payload) :cached)))))))
                (ignore report)
                (insert (json-encode clean) "\n")))
            (princ "Wrote anonymized data/real-trace-bench.json\n")))
      (lispm-kernel-stop runtime))))
