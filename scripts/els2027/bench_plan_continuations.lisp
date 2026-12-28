;;;; bench_plan_continuations.lisp --- Reproducible SBCL benchmarks for ELS 2027
;;;;
;;;; Measures:
;;;;   B1: Applicative wave parallelism + CSE dedup vs sequential baseline
;;;;   B2: Selective :branch pruning + dynamic :splice compile/verify latency
;;;;   B3: Wave-boundary suspend / export (HMAC snapshot-v1) / resume (:none vs :snapshot) scaling
;;;;   B4: Resume-contract conformance checks (6 properties)
;;;;
;;;; Usage:
;;;;   sbcl --non-interactive --no-sysinit --no-userinit --load scripts/els2027/bench_plan_continuations.lisp

(require :asdf)
(defparameter *els2027-script-dir*
  (make-pathname :name nil :type nil :defaults (or *load-truename* *default-pathname-defaults*)))
(defparameter *els2027-paper-root*
  (truename (merge-pathnames "../../" *els2027-script-dir*)))
(defparameter *els2027-kernel-root*
  (truename (merge-pathnames "../lispm-kernel/" *els2027-paper-root*)))
(push *els2027-kernel-root* asdf:*central-registry*)
(asdf:load-system "lispm-kernel" :silent t)

(defpackage #:els2027-bench
  (:use #:cl))
(in-package #:els2027-bench)

(defun now-us ()
  "Monotonic wall-clock time in microseconds."
  (multiple-value-bind (sec nsec) (sb-unix:clock-gettime sb-unix:clock-monotonic)
    (+ (* sec 1000000) (truncate nsec 1000))))

(defun percentile (sorted-list p)
  (let* ((n (length sorted-list))
         (idx (min (1- n) (max 0 (floor (* p (1- n)))))))
    (nth idx sorted-list)))

(defun summarize-us (samples)
  (let ((s (sort (copy-list samples) #'<)))
    (list :n (length s)
          :min-us (first s)
          :p50-us (percentile s 0.50)
          :p95-us (percentile s 0.95)
          :p99-us (percentile s 0.99)
          :max-us (car (last s)))))

(defun make-temp-dir (prefix)
  (let ((dir (format nil "/tmp/~A-~D-~D" prefix (sb-posix:getpid) (random 1000000))))
    (ensure-directories-exist (concatenate 'string dir "/"))
    dir))

(defun rm-rf (dir)
  (uiop:delete-directory-tree (uiop:ensure-directory-pathname dir) :validate t :if-does-not-exist :ignore))

(defun write-text (path text)
  (ensure-directories-exist path)
  (with-open-file (out path :direction :output :if-exists :supersede)
    (write-string text out)))

(defun make-corpus (dir count bytes-per-file)
  (let ((body (make-string bytes-per-file :initial-element #\x))
        (paths '()))
    (dotimes (i count)
      (let ((p (format nil "~A/f~3,'0D.txt" dir i)))
        (write-text p (format nil "file-~D~%~A~%" i body))
        (push p paths)))
    (nreverse paths)))

;;;; B1: Applicative wave parallelism + CSE dedup vs sequential baseline
(defun run-b1 ()
  (let* ((dir (make-temp-dir "els-b1"))
         (files (make-corpus dir 32 8192))
         ;; 32 unique files + 16 duplicate reads = 48 total calls
         (calls-48 (append (loop for p in files for i from 0
                                 collect `(:perform :read-file :id ,(format nil "r~D" i) :path ,p))
                           (loop for i below 16
                                 collect `(:perform :read-file :id ,(format nil "d~D" i) :path ,(nth i files)))))
         (seq-plan `(:seq ,@calls-48))
         (par-plan `(:par ,@calls-48))
         (seq-samples '())
         (par-1t-samples '())
         (par-nocache-samples '())
         (par-alg-samples '())
         (seq-stats nil)
         (par-1t-stats nil)
         (par-8t-cold-stats nil)
         (par-8t-cached-stats nil))
    (unwind-protect
        (progn
          ;; Warmup
          (lispm-kernel/plan:execute-plan seq-plan :root dir :threads 1 :use-cache nil)
          (lispm-kernel/plan:execute-plan par-plan :root dir :threads 1 :use-cache nil)
          (lispm-kernel/plan:execute-plan par-plan :root dir :threads 8 :use-cache nil)
          (lispm-kernel/plan:execute-plan par-plan :root dir :threads 8 :use-cache t)
          (dotimes (_ 25)
            ;; Sequential baseline (no dedup, 1 thread)
            (let ((t0 (now-us)))
              (let ((res (lispm-kernel/plan:execute-plan seq-plan :root dir :threads 1 :use-cache nil)))
                (push (- (now-us) t0) seq-samples)
                (setf seq-stats (getf res :stats))))
            ;; Ablation: CSE dedup only, 1 thread
            (let ((t0 (now-us)))
              (let ((res (lispm-kernel/plan:execute-plan par-plan :root dir :threads 1 :use-cache nil)))
                (push (- (now-us) t0) par-1t-samples)
                (setf par-1t-stats (getf res :stats))))
            ;; Parallel waves without cache (CSE dedup + 8 threads)
            (let ((t0 (now-us)))
              (let ((res (lispm-kernel/plan:execute-plan par-plan :root dir :threads 8 :use-cache nil)))
                (push (- (now-us) t0) par-nocache-samples)
                (setf par-8t-cold-stats (getf res :stats))))
            ;; Full Algebraic Plan (CSE dedup + stamp cache + 8 threads)
            (let ((t0 (now-us)))
              (let ((res (lispm-kernel/plan:execute-plan par-plan :root dir :threads 8 :use-cache t)))
                (push (- (now-us) t0) par-alg-samples)
                (setf par-8t-cached-stats (getf res :stats)))))
          (list :seq-1t (summarize-us seq-samples)
                :par-1t-cold (summarize-us par-1t-samples)
                :par-8t-cold (summarize-us par-nocache-samples)
                :par-8t-cached (summarize-us par-alg-samples)
                :seq-1t-stats seq-stats
                :par-1t-cold-stats par-1t-stats
                :par-8t-cold-stats par-8t-cold-stats
                :par-8t-cached-stats par-8t-cached-stats))
      (rm-rf dir))))

;;;; B2: Selective :branch pruning + dynamic :splice compile/verify latency
(defun run-b2 ()
  (let* ((dir (make-temp-dir "els-b2"))
         (files (make-corpus dir 32 8192))
         (hot-files (subseq files 0 16))
         (cold-files (subseq files 16 32))
         (eager-plan `(:par ,@(loop for p in files for i from 0
                                    collect `(:perform :read-file :id ,(format nil "e~D" i) :path ,p))))
         (direct-16-plan `(:par ,@(loop for p in hot-files for i from 0
                                        collect `(:perform :read-file :id ,(format nil "d~D" i) :path ,p))))
         (branch-plan `(:seq
                        (:call :echo :id "cond" :value t)
                        (:branch (:id "br" :test (:truthy (:ref "cond")))
                                 (:returning (:ref "h0")
                                   (:par ,@(loop for p in hot-files for i from 0
                                                 collect `(:perform :read-file :id ,(format nil "h~D" i) :path ,p))))
                                 (:returning (:ref "c0")
                                   (:par ,@(loop for p in cold-files for i from 0
                                                 collect `(:perform :read-file :id ,(format nil "c~D" i) :path ,p)))))))
         (eager-samples '())
         (direct-16-samples '())
         (branch-samples '())
         (static-2op-samples '())
         (splice-ok-samples '())
         (splice-deny-samples '())
         (subplan-ok `(:returning (:ref "s1")
                        (:par (:perform :read-file :id "s1" :path ,(first hot-files))
                              (:perform :stat-file :id "s2" :path ,(second hot-files)))))
         (static-2op-plan `(:seq (:call :echo :id "gen" :value t)
                                 (:par (:perform :read-file :id "s1" :path ,(first hot-files))
                                       (:perform :stat-file :id "s2" :path ,(second hot-files)))))
         (subplan-bad `(:perform :write-file :id "bad" :path ,(first hot-files) :content "nope")))
    (unwind-protect
        (progn
          (dotimes (_ 30)
            (let ((t0 (now-us)))
              (lispm-kernel/plan:execute-plan eager-plan :root dir :threads 1 :use-cache nil)
              (push (- (now-us) t0) eager-samples))
            (let ((t0 (now-us)))
              (lispm-kernel/plan:execute-plan direct-16-plan :root dir :threads 1 :use-cache nil)
              (push (- (now-us) t0) direct-16-samples))
            (let ((t0 (now-us)))
              (lispm-kernel/plan:execute-plan branch-plan :root dir :threads 1 :use-cache nil)
              (push (- (now-us) t0) branch-samples)))
          (dotimes (_ 100)
            ;; Matched-work static 2-op baseline
            (let ((t0 (now-us)))
              (lispm-kernel/plan:execute-plan static-2op-plan :root dir :sandbox :interactive :use-cache nil)
              (push (- (now-us) t0) static-2op-samples))
            ;; Allowed dynamic :splice under (:read-fs) ceiling
            (let* ((p `(:seq (:call :echo :id "gen" :value ,subplan-ok)
                             (:splice :id "sp" :plan (:ref "gen") :allow (:read-fs))))
                   (t0 (now-us)))
              (lispm-kernel/plan:execute-plan p :root dir :sandbox :interactive :use-cache nil)
              (push (- (now-us) t0) splice-ok-samples))
            ;; Over-privileged :splice rejected fail-closed before execution
            (let* ((p `(:seq (:call :echo :id "gen" :value ,subplan-bad)
                             (:splice :id "sp" :plan (:ref "gen") :allow (:read-fs))))
                   (t0 (now-us)))
              (handler-case
                  (lispm-kernel/plan:execute-plan p :root dir :sandbox :interactive :use-cache nil)
                (lispm-kernel/plan:plan-effect-error ()
                  (push (- (now-us) t0) splice-deny-samples)))))
          (list :eager-32-1t (summarize-us eager-samples)
                :direct-16-1t (summarize-us direct-16-samples)
                :selective-16-1t (summarize-us branch-samples)
                :static-2op (summarize-us static-2op-samples)
                :splice-allow (summarize-us splice-ok-samples)
                :splice-deny (summarize-us splice-deny-samples)))
      (rm-rf dir))))

;;;; B3: Wave-boundary suspend / export / resume scaling over N observed files
(defun run-b3 ()
  (let ((rows '()))
    (dolist (n '(1 10 50 200 500))
      (let* ((dir (make-temp-dir (format nil "els-b3-~D" n)))
             (files (make-corpus dir n 256))
             (plan `(:seq
                     (:par ,@(loop for p in files for i from 0
                                   collect `(:perform :stat-file :id ,(format nil "st~D" i) :path ,p)))
                     (:perform :llm-complete :id "ask" :prompt "review")
                     (:call :echo :id "done" :value (:ref "ask"))))
             (suspend-us '())
             (export-us '())
             (resume-none-us '())
             (resume-snap-us '())
             (cold-resume-snap-us '())
             (stale-us '())
             (export-bytes 0))
        (unwind-protect
            (progn
              (dotimes (_ 15)
                ;; Suspend + export + resident resume (:consistency :snapshot) + cold resume
                (let* ((t0 (now-us))
                       (susp (lispm-kernel/plan:execute-plan
                              plan :root dir :sandbox :interactive :allow-suspend t
                              :consistency :snapshot :threads 8 :use-cache nil))
                       (t1 (now-us))
                       (h (getf susp :handle))
                       (snap (lispm-kernel/plan:export-durable-continuation h))
                       (t2 (now-us)))
                  (push (- t1 t0) suspend-us)
                  (push (- t2 t1) export-us)
                  (setf export-bytes (length (prin1-to-string snap)))
                  (let ((t3 (now-us)))
                    (lispm-kernel/plan:resume-plan h '((:id "ask" :value "ok")))
                    (push (- (now-us) t3) resume-snap-us))
                  (let ((t4 (now-us)))
                    (lispm-kernel/plan:resume-plan snap '((:id "ask" :value "ok")))
                    (push (- (now-us) t4) cold-resume-snap-us)))
                ;; Resume (:consistency :frozen-prefix)
                (let* ((susp (lispm-kernel/plan:execute-plan
                              plan :root dir :sandbox :interactive :allow-suspend t
                              :consistency :frozen-prefix :threads 8 :use-cache nil))
                       (h (getf susp :handle))
                       (t3 (now-us)))
                  (lispm-kernel/plan:resume-plan h '((:id "ask" :value "ok")))
                  (push (- (now-us) t3) resume-none-us)))
              ;; Stale detection latency (mutate 1 file out of N)
              (dotimes (_ 10)
                (let* ((susp (lispm-kernel/plan:execute-plan
                              plan :root dir :sandbox :interactive :allow-suspend t
                              :consistency :snapshot :threads 8 :use-cache nil))
                       (h (getf susp :handle)))
                  (write-text (car (last files)) (format nil "mutated-~D" (random 1000000)))
                  (let ((t0 (now-us)))
                    (handler-case
                        (lispm-kernel/plan:resume-plan h '((:id "ask" :value "ok")))
                      (lispm-kernel/plan:plan-snapshot-stale-error ()
                        (push (- (now-us) t0) stale-us))))))
              (push (list :n n
                          :export-bytes export-bytes
                          :suspend (summarize-us suspend-us)
                          :export (summarize-us export-us)
                          :resume-none (summarize-us resume-none-us)
                          :resume-snapshot (summarize-us resume-snap-us)
                          :cold-resume-snapshot (summarize-us cold-resume-snap-us)
                          :stale-reject (summarize-us stale-us))
                    rows))
          (rm-rf dir))))
    (nreverse rows)))

;;;; B4: Resume-contract conformance checks (6 properties)
(defun run-b4 ()
  (let* ((dir (make-temp-dir "els-b4"))
         (f1 (format nil "~A/a.txt" dir))
         (results '()))
    (unwind-protect
        (progn
          (write-text f1 "v1")
          ;; 1. Prefix continuation (no re-execution of prefix wave)
          (let* ((prefix-runs 0)
                 (execs (let ((ht (make-hash-table :test #'equal)))
                          (setf (gethash :echo ht)
                                (lambda (args)
                                  (when (equal (getf args :value) :prefix)
                                    (incf prefix-runs))
                                  (getf args :value)))
                          ht))
                 (p '(:seq (:call :echo :id "p" :value :prefix)
                           (:perform :llm-complete :id "l" :prompt "hi")
                           (:call :echo :id "end" :value (:ref "l"))))
                 (s (lispm-kernel/plan:execute-plan p :root dir :executors execs :allow-suspend t))
                 (d (lispm-kernel/plan:resume-plan (getf s :handle) '((:id "l" :value "ok")))))
            (push (list :property "prefix-continuation"
                        :pass (and (eq (getf d :status) :completed) (= prefix-runs 1)))
                  results))
          ;; 2. One-shot linearity for write-bearing plan (concurrent CAS race)
          (let* ((execs (let ((ht (make-hash-table :test #'equal)))
                          (setf (gethash :write-file ht) (lambda (args) (declare (ignore args)) t))
                          ht))
                 (p `(:seq (:perform :human-approve :id "go" :prompt "ok?")
                           (:perform :write-file :id "w" :path ,f1 :content "x")))
                 (s (lispm-kernel/plan:execute-plan p :root dir :executors execs :allow-suspend t))
                 (h (getf s :handle))
                 (gate (sb-thread:make-semaphore :count 0))
                 (ok-count 0)
                 (rej-count 0)
                 (lock (sb-thread:make-mutex)))
            (let ((threads
                    (loop repeat 2
                          collect (sb-thread:make-thread
                                   (lambda ()
                                     (sb-thread:wait-on-semaphore gate)
                                     (handler-case
                                         (let ((d (lispm-kernel/plan:resume-plan h '((:id "go" :value t)))))
                                           (when (eq (getf d :status) :completed)
                                             (sb-thread:with-mutex (lock) (incf ok-count))))
                                       (lispm-kernel/plan:plan-continuation-error ()
                                         (sb-thread:with-mutex (lock) (incf rej-count)))))))))
              (sb-thread:signal-semaphore gate 2)
              (mapc #'sb-thread:join-thread threads))
            (push (list :property "one-shot-write-linearity"
                        :pass (and (= ok-count 1) (= rej-count 1)))
                  results))
          ;; 3. Multi-shot fork isolation & identical-input determinism
          (let* ((p `(:seq (:perform :read-file :id "r" :path ,f1)
                           (:perform :llm-complete :id "l" :prompt "branch")
                           (:call :echo :id "end" :value (:ref "l"))))
                 (s (lispm-kernel/plan:execute-plan p :root dir :sandbox :interactive :allow-suspend t))
                 (h (getf s :handle))
                 (d1 (lispm-kernel/plan:resume-plan h '((:id "l" :value "A"))))
                 (d1b (lispm-kernel/plan:resume-plan h '((:id "l" :value "A"))))
                 (d2 (lispm-kernel/plan:resume-plan h '((:id "l" :value "B")))))
            (push (list :property "multi-shot-fork-determinism"
                        :pass (and (equal (getf (car (last (getf d1 :results))) :value) "A")
                                   (equal (getf (car (last (getf d1b :results))) :value) "A")
                                   (equal (getf (car (last (getf d2 :results))) :value) "B")))
                  results))
          ;; 4. Stale external file edit fail-closed
          (let* ((p `(:seq (:perform :read-file :id "r" :path ,f1)
                           (:perform :llm-complete :id "l" :prompt "check")
                           (:call :echo :id "end" :value (:ref "l"))))
                 (s (lispm-kernel/plan:execute-plan p :root dir :sandbox :interactive
                                                    :allow-suspend t :consistency :snapshot))
                 (rejected nil))
            (write-text f1 "v2-longer-content")
            (handler-case (lispm-kernel/plan:resume-plan (getf s :handle) '((:id "l" :value "ok")))
              (lispm-kernel/plan:plan-snapshot-stale-error () (setf rejected t)))
            (push (list :property "stale-file-fail-closed" :pass rejected) results))
          ;; 5. Cold snapshot-v1 HMAC verification rejects tampered payload
          (let* ((p `(:seq (:perform :llm-complete :id "l" :prompt "hi")
                           (:call :echo :id "end" :value (:ref "l"))))
                 (s (lispm-kernel/plan:execute-plan p :root dir :sandbox :interactive :allow-suspend t))
                 (snap (lispm-kernel/plan:export-durable-continuation (getf s :handle)))
                 (bad (copy-tree snap))
                 (tamper-rejected nil))
            (setf (getf bad :mac) "0000000000000000000000000000000000000000000000000000000000000000")
            (handler-case (lispm-kernel/plan:resume-plan bad '((:id "l" :value "ok")))
              (lispm-kernel/plan:plan-continuation-error () (setf tamper-rejected t)))
            (push (list :property "hmac-tamper-rejection" :pass tamper-rejected) results))
          ;; 6. Resident memory cap enforced fail-closed
          (let ((lispm-kernel/plan::*plan-max-resident-bytes* 4096)
                (big (make-string 12000 :initial-element #\Z))
                (budget-rejected nil))
            (handler-case
                (lispm-kernel/plan:execute-plan
                 `(:seq (:call :echo :id "p" :value ,big)
                        (:perform :llm-complete :id "l" :prompt "cap"))
                 :root dir :max-bytes nil :sandbox :interactive :allow-suspend t)
              (lispm-kernel/plan:plan-budget-error () (setf budget-rejected t)))
            (push (list :property "resident-memory-cap" :pass budget-rejected) results))
          (nreverse results))
      (rm-rf dir))))

(defun write-json-plist (stream obj)
  (cond
    ((null obj) (write-string "null" stream))
    ((eq obj t) (write-string "true" stream))
    ((integerp obj) (format stream "~D" obj))
    ((floatp obj) (format stream "~,3F" obj))
    ((stringp obj) (format stream "~S" obj))
    ((keywordp obj) (format stream "~S" (string-downcase (symbol-name obj))))
    ((and (consp obj) (keywordp (car obj)))
     (write-char #\{ stream)
     (loop for (k v) on obj by #'cddr
           for first = t then nil
           do (unless first (write-string ", " stream))
              (format stream "~S: " (string-downcase (symbol-name k)))
              (write-json-plist stream v))
     (write-char #\} stream))
    ((consp obj)
     (write-char #\[ stream)
     (loop for elem in obj
           for first = t then nil
           do (unless first (write-string ", " stream))
              (write-json-plist stream elem))
     (write-char #\] stream))
    (t (format stream "~S" (princ-to-string obj)))))

(defun main ()
  (let* ((out-path (namestring (merge-pathnames "data/els2027/kernel-plan-bench.json"
                                                cl-user::*els2027-paper-root*)))
         (data (list :sbcl (lisp-implementation-version)
                     :arch (machine-type)
                     :b1-applicative (run-b1)
                     :b2-selective-splice (run-b2)
                     :b3-continuation-scaling (run-b3)
                     :b4-resume-conformance (run-b4))))
    (ensure-directories-exist out-path)
    (with-open-file (out out-path :direction :output :if-exists :supersede)
      (write-json-plist out data)
      (terpri out))
    (format t "Wrote ~A~%" out-path)))

(main)
