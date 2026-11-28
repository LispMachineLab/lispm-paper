;;; bench_harness.el --- Harness-level benchmarks for §6.4 -*- lexical-binding: t; -*-
;;; Measures:
;;;   1. Tool schema footprint: Core session tools vs. Eager all-tools vs. MCP catalog
;;;   2. `run_lisp' replay continuation across M = {1, 5, 10} human approvals on 40 files
;;;      vs. sequential JSON tool calls (turns, context payload bytes/tokens, actual tool invocations, replay ms)
;;;   3. `lispm-transcript-parse' scaling (10k, 50k, 120k tokens): byte-exact roundtrip,
;;;      cold full parse latency vs. incremental prefix-folded (`lispm-transcript--folded') append latency.

(require 'cl-lib)
(require 'json)

(defconst lp-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name)))))

(defconst lp-agents-root
  (file-name-directory (directory-file-name lp-root)))

(require 'package)
(setq package-user-dir (expand-file-name "lisp_machine/.deps" lp-agents-root))
(package-initialize)

(add-to-list 'load-path (expand-file-name "lisp_machine/lisp" lp-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-kit" lp-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-ui" lp-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-finder" lp-agents-root))
(add-to-list 'load-path (expand-file-name "lispm-auth" lp-agents-root))

(require 'lispm)
(require 'lispm-lisp)
(require 'lispm-lisp-macros)
(require 'lispm-develop)

(defun lp--median (vals)
  (let* ((s (sort (copy-sequence vals) #'<))
         (n (length s)))
    (if (zerop n) 0.0 (nth (/ n 2) s))))

;;;; 1. Tool Schema Footprint

(defun lp-bench-schemas (temp-root)
  (let* ((lispm-directory (expand-file-name "lispm-dir" temp-root))
         (lispm-git nil)
         (agent (lispm-start 'assistant temp-root))
         (core-tools (lispm-agent-tools* agent))
         (core-schemas (mapcar #'lispm-tool-schema core-tools))
         (core-json (json-encode core-schemas))
         (all-tools (let (acc)
                      (maphash (lambda (_k v) (push v acc)) lispm-tools--registry)
                      acc))
         (all-schemas (mapcar #'lispm-tool-schema all-tools))
         (all-json (json-encode all-schemas)))
    (unwind-protect
        `((core_tool_count . ,(length core-tools))
          (core_schema_bytes . ,(string-bytes core-json))
          (core_est_tokens . ,(/ (string-bytes core-json) 4))
          (all_builtin_deferred_count . ,(length all-tools))
          (all_builtin_deferred_bytes . ,(string-bytes all-json))
          (all_builtin_deferred_est_tokens . ,(/ (string-bytes all-json) 4)))
      (when (buffer-live-p (lispm-agent-buffer agent))
        (kill-buffer (lispm-agent-buffer agent))))))

;;;; 2. `run_lisp' Replay Continuation vs. Sequential JSON Tool Calls (40 files)

(defun lp-make-40-files (dir match-count)
  "Create 40 realistic .el files (~4 KiB each) in DIR; MATCH-COUNT have `Copyright (C) 2025'."
  (delete-directory dir t)
  (make-directory dir t)
  (let ((body (mapconcat (lambda (k)
                           (format "(defun sample-fn-%02d (x y)\n  \"Compute sample value %d from X and Y.\"\n  (+ (* x %d) y))\n"
                                   k k (1+ k)))
                         (number-sequence 1 38) "\n")))
    (dotimes (i 40)
      (with-temp-file (expand-file-name (format "mod-%02d.el" i) dir)
        (insert (format ";;; mod-%02d.el --- Module %d -*- lexical-binding: t; -*-\n;; Copyright (C) %s Example\n\n%s\n;;; mod-%02d.el ends here\n"
                        i i (if (< i match-count) "2025" "2026") body i))))))

(defun lp-bench-sequential-json (project-dir match-count)
  "Simulate traditional JSON tool-calling footprints & execution over 40 files + MATCH-COUNT edits."
  (lp-make-40-files project-dir match-count)
  (let* ((lispm-directory (expand-file-name "../lispm-seq" project-dir))
         (lispm-git nil)
         (lispm-save-edits t)
         (agent (lispm-start 'assistant project-dir))
         (lispm-current-agent agent)
         (read-tool (lispm-get-tool "read_file"))
         (edit-tool (lispm-get-tool "edit_file"))
         (context-bytes 0)
         (turns 0)
         (t0 (float-time)))
    (unwind-protect
        (progn
          (dolist (f (sort (directory-files project-dir nil "\\.el\\'") #'string<))
            (cl-incf turns)
            (let ((in `((path . ,f))))
              (cl-incf context-bytes (string-bytes (json-encode in)))
              (lispm-tool-invoke
               read-tool in
               (lambda (res _err)
                 (cl-incf context-bytes (string-bytes res))
                 (when (string-search "Copyright (C) 2025" res)
                   (cl-incf turns)
                   (let ((ein `((why . "Update year")
                                (path . ,f)
                                (old_text . "Copyright (C) 2025")
                                (new_text . "Copyright (C) 2026"))))
                     (cl-incf context-bytes (string-bytes (json-encode ein)))
                     (lispm-tool-invoke
                      edit-tool ein
                      (lambda (eres _eerr)
                        (cl-incf context-bytes (string-bytes eres))))))))))
          (let ((elapsed-ms (* 1000.0 (- (float-time) t0))))
            ;; Clean up visited buffers
            (dolist (buf (buffer-list))
              (when (and (buffer-file-name buf)
                         (string-prefix-p (expand-file-name project-dir)
                                          (expand-file-name (buffer-file-name buf))))
                (kill-buffer buf)))
            `((matches . ,match-count)
              (llm_round_trips . ,turns)
              (transcript_payload_bytes . ,context-bytes)
              (transcript_est_tokens . ,(/ context-bytes 4))
              (exec_ms . ,elapsed-ms))))
      (when (buffer-live-p (lispm-agent-buffer agent))
        (kill-buffer (lispm-agent-buffer agent))))))

(defun lp-bench-run-lisp-replay (project-dir match-count)
  "Execute real `run_lisp' over 40 files under `((read . auto) (write . ask))',
suspending and approving each of MATCH-COUNT edits to measure deterministic replay."
  (let (elapsed-samples read-invocations edit-invocations approvals-asked payload-bytes)
    (dotimes (_ 5)
      (lp-make-40-files project-dir match-count)
      (let* ((lispm-directory (expand-file-name "../lispm-rl" project-dir))
             (lispm-git nil)
             (lispm-save-edits t)
             (lispm-show-edits nil)
             (agent (lispm-start 'assistant project-dir))
             (call-id "toolu_bench_rl")
             (run-lisp-tool (lispm-get-tool "run_lisp"))
             (code "(let ((edited 0))\n  (dolist (f (directory-files \".\" nil \"\\\\.el\\\\'\"))\n    (when (string-search \"Copyright (C) 2025\" (read_file :path f))\n      (edit_file :path f :old-text \"Copyright (C) 2025\" :new-text \"Copyright (C) 2026\" :why \"Update copyright year\")\n      (setq edited (1+ edited))))\n  edited)")
             (actual-reads 0)
             (actual-edits 0)
             (asks 0)
             (finished nil)
             (final-text nil)
             (orig-invoke (symbol-function 'lispm-tool-invoke)))
        (setf (lispm-agent-policy agent) '((read . auto) (lisp . auto) (write . ask)))
        (puthash call-id (list :id call-id :name "run_lisp" :status 'run)
                 (lispm-agent-pending agent))
        (unwind-protect
            (cl-letf (((symbol-function 'lispm--ask-approval)
                       (lambda (ag id)
                         ;; Auto-approve on next event-loop tick to exercise full suspend + replay!
                         (cl-incf asks)
                         (run-at-time 0 nil (lambda () (lispm-resolve ag id 'approve)))))
                      ((symbol-function 'lispm-tool-invoke)
                       (lambda (tool input done)
                         (when (equal (lispm-tool-name tool) "read_file")
                           (cl-incf actual-reads))
                         (when (equal (lispm-tool-name tool) "edit_file")
                           (cl-incf actual-edits))
                         (funcall orig-invoke tool input done))))
              (let ((lispm-current-agent agent)
                    (lispm-current-call call-id)
                    (t0 (float-time))
                    (deadline (+ (float-time) 20.0)))
                (funcall orig-invoke run-lisp-tool `((code . ,code))
                         (lambda (text errorp)
                           (when errorp (error "run_lisp failed: %s" text))
                           (setq final-text text finished t)))
                (while (and (not finished) (< (float-time) deadline))
                  (accept-process-output nil 0.0005))
                (unless finished (error "run_lisp replay timed out"))
                (push (* 1000.0 (- (float-time) t0)) elapsed-samples)
                (setq read-invocations actual-reads
                      edit-invocations actual-edits
                      approvals-asked asks
                      payload-bytes (+ (string-bytes (json-encode `((code . ,code))))
                                       (string-bytes final-text)))))
          (dolist (buf (buffer-list))
            (when (and (buffer-file-name buf)
                       (string-prefix-p (expand-file-name project-dir)
                                        (expand-file-name (buffer-file-name buf))))
              (kill-buffer buf)))
          (when (buffer-live-p (lispm-agent-buffer agent))
            (kill-buffer (lispm-agent-buffer agent))))))
    `((matches . ,match-count)
      (llm_round_trips . 1)
      (approvals_suspended_and_replayed . ,approvals-asked)
      (total_replay_passes . ,(1+ approvals-asked))
      (actual_read_file_effects . ,read-invocations)
      (actual_edit_file_effects . ,edit-invocations)
      (transcript_payload_bytes . ,payload-bytes)
      (transcript_est_tokens . ,(/ payload-bytes 4))
      (total_exec_and_replay_ms . ,(lp--median elapsed-samples)))))

;;;; 3. `lispm-transcript-parse' Scaling & Byte-Exact Round-Trip (10k, 50k, 120k tokens)

(defun lp-bench-transcript-scale (target-tokens)
  "Build an Org session transcript of ~TARGET-TOKENS (~4 bytes/token), verify
byte-exact round-trip of tricky Org-escaped replies & thinking JSON, and measure
both cold full parse and incremental turn-append parse (`lispm-transcript--folded')."
  (let* ((target-bytes (* target-tokens 4))
         (reply-sample (concat "Here is the analysis:\n"
                               "* Not an Org heading (escaped by comma)\n"
                               "#+begin_src emacs-lisp\n"
                               "(defun foo (x) (+ x 1))\n"
                               "#+end_src\n"
                               (make-string 1400 ?a)))
         (thinking-block `((type . "thinking")
                           (thinking . "Step 1: check invariants.\n* edge case")
                           (signature . "sig_abc123def456")))
         (turn-chunk
          (concat "* User\n"
                  (lispm-transcript-body (concat "Inspect module state.\n" (make-string 400 ?u)))
                  "* Assistant\n"
                  (lispm-transcript--raw thinking-block)
                  "** Reply\n"
                  (lispm-transcript-body reply-sample)
                  (lispm-transcript--tool-use
                   `((id . "toolu_01") (name . "read_file") (input . ((path . "lisp/a.el"))))
                   "DONE")
                  (lispm-transcript-result (make-string 1600 ?r) nil)))
         (turns (max 2 (ceiling (/ (float target-bytes) (string-bytes turn-chunk)))))
         cold-samples incr-samples actual-bytes roundtrip-ok msg-count)
    (with-temp-buffer
      (org-mode)
      (insert (lispm-transcript-header "bench@lispm" '(("id" . "bench-1") ("role" . "assistant"))))
      (insert "* System\n" (lispm-transcript-body "You are LispM.\n"))
      (dotimes (_ turns)
        (insert turn-chunk))
      (setq actual-bytes (buffer-size))
      ;; Verify byte-exact round-trip on parsed assistant reply & thinking signature
      (let* ((parsed (lispm-transcript-parse))
             (msgs (plist-get parsed :messages))
             (first-asst (cl-find-if (lambda (m) (equal (alist-get 'role m) "assistant")) msgs))
             (content (alist-get 'content first-asst))
             (t-blk (aref content 0))
             (r-blk (aref content 1)))
        (setq msg-count (length msgs)
              roundtrip-ok (and (equal (alist-get 'thinking t-blk)
                                       "Step 1: check invariants.\n* edge case")
                                (equal (alist-get 'signature t-blk) "sig_abc123def456")
                                (equal (alist-get 'text r-blk) reply-sample)
                                t)))
      ;; Measure 7 cold full parses (clearing `lispm-transcript--folded')
      (dotimes (_ 7)
        (setq lispm-transcript--folded nil
              lispm-transcript--changed (point-min))
        (let ((t0 (float-time)))
          (lispm-transcript-parse)
          (push (* 1000.0 (- (float-time) t0)) cold-samples)))
      ;; Measure 7 incremental tail-append parses (`lispm-transcript--folded' active)
      (lispm-transcript-parse)
      (dotimes (_ 7)
        (goto-char (point-max))
        (let ((pos (point)))
          (insert "* User\nIncremental follow-up question.\n")
          (let ((t0 (float-time)))
            (lispm-transcript-parse)
            (push (* 1000.0 (- (float-time) t0)) incr-samples))
          (delete-region pos (point-max))
          (lispm-transcript-parse))))
    `((target_tokens . ,target-tokens)
      (actual_bytes . ,actual-bytes)
      (est_tokens . ,(/ actual-bytes 4))
      (messages_parsed . ,msg-count)
      (byte_exact_roundtrip . ,roundtrip-ok)
      (cold_parse_ms . ,(lp--median cold-samples))
      (incremental_append_parse_ms . ,(lp--median incr-samples)))))

(let* ((tmp (make-temp-file "lispm-harness-bench-" t))
       (proj (expand-file-name "proj40" tmp)))
  (unwind-protect
      (let* ((schemas (lp-bench-schemas tmp))
             (seq1 (lp-bench-sequential-json proj 1))
             (seq5 (lp-bench-sequential-json proj 5))
             (seq10 (lp-bench-sequential-json proj 10))
             (rl1 (lp-bench-run-lisp-replay proj 1))
             (rl5 (lp-bench-run-lisp-replay proj 5))
             (rl10 (lp-bench-run-lisp-replay proj 10))
             (tr10k (lp-bench-transcript-scale 10000))
             (tr50k (lp-bench-transcript-scale 50000))
             (tr120k (lp-bench-transcript-scale 120000))
             (report `((schemas . ,schemas)
                       (refactor_40_files
                        . ((sequential_json . ,(vector seq1 seq5 seq10))
                           (run_lisp_replay . ,(vector rl1 rl5 rl10))))
                       (transcript_scaling . ,(vector tr10k tr50k tr120k)))))
        (with-temp-file (expand-file-name "data/harness-bench.json" lp-root)
          (insert (json-encode report) "\n"))
        (princ "Wrote data/harness-bench.json\n"))
    (ignore-errors (delete-directory tmp t))))
