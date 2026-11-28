;;;; bench_csp_micro.lisp --- Microbenchmarks for lispm-kernel v0.9.0 CSP primitives
;;;; Measures:
;;;;   1. Full wire + P_scheduler round-trip dispatch throughput & latency (C = 1..64)
;;;;   2. Targeted cancel-token wakeup latency (in-memory wait gate & POSIX poll wakeup-pipe)
;;;;   3. Credit-sink 4 MiB byte-budget enforcement & control-message bypass latency

(require :asdf)

(let* ((this-dir (uiop:pathname-directory-pathname *load-truename*))
       (paper-root (uiop:pathname-parent-directory-pathname this-dir))
       (kernel-root (merge-pathnames "../lispm-kernel/" paper-root)))
  (push kernel-root asdf:*central-registry*)
  (asdf:load-system "lispm-kernel"))

(in-package #:lispm-kernel)

(defparameter *paper-root*
  (uiop:pathname-parent-directory-pathname
   (uiop:pathname-directory-pathname *load-truename*)))

(defun now-us ()
  "High-resolution real time in microseconds."
  (* 1000000.0d0 (/ (coerce (get-internal-real-time) 'double-float)
                    (coerce internal-time-units-per-second 'double-float))))

(defun quantile (samples q)
  (let* ((sorted (sort (copy-seq samples) #'<))
         (n (length sorted))
         (idx (min (1- n) (max 0 (floor (* q n))))))
    (elt sorted idx)))

(defun bench-dispatch-concurrency (concurrency total-requests)
  "Submit TOTAL-REQUESTS `echo' wire lines keeping up to CONCURRENCY in flight."
  (let* ((done-mbox (lispm-kernel/csp:make-mbox :name "bench-done"))
         (submit-times (make-hash-table :test #'eql))
         (latencies (make-array total-requests :element-type 'double-float :fill-pointer 0))
         (kernel (start-kernel
                  (lambda (lines)
                    (dolist (line (if (listp lines) lines (list lines)))
                      (let ((msg (lispm-kernel/wire:read-message line)))
                        (when (and (consp msg) (eq (first msg) :done))
                          (lispm-kernel/csp:mbox-send done-mbox (cons (second msg) (now-us)))))))
                  :cpu-workers 4 :io-workers 4 :subworkers 3)))
    (unwind-protect
         (progn
           ;; Warmup
           (setf (gethash 999999 submit-times) (now-us))
           (handle-line kernel "(submit 999999 echo 0 :owner 1 :generation 1 :priority 0)")
           (lispm-kernel/csp:mbox-recv done-mbox :timeout 5)
           (remhash 999999 submit-times)
           ;; Timed run
           (let ((t-start (now-us))
                 (next-id 1)
                 (in-flight 0)
                 (completed 0))
             (loop while (< completed total-requests)
                   do (loop while (and (< in-flight concurrency)
                                       (<= next-id total-requests))
                            do (let ((id next-id))
                                 (incf next-id)
                                 (incf in-flight)
                                 (setf (gethash id submit-times) (now-us))
                                 (handle-line
                                  kernel
                                  (format nil "(submit ~D echo ~D :owner ~D :generation 1 :priority 0)"
                                          id id (1+ (mod id 8))))))
                      (multiple-value-bind (pair ok)
                          (lispm-kernel/csp:mbox-recv done-mbox :timeout 5)
                        (unless ok (error "Timed out waiting for echo completion"))
                        (decf in-flight)
                        (incf completed)
                        (let ((t0 (gethash (car pair) submit-times)))
                          (when t0
                            (vector-push (- (cdr pair) t0) latencies)))))
             (let* ((elapsed-s (/ (- (now-us) t-start) 1000000.0d0))
                    (rps (/ total-requests elapsed-s)))
               (list :concurrency concurrency
                     :requests total-requests
                     :throughput-rps (round rps)
                     :p50-us (quantile latencies 0.50d0)
                     :p95-us (quantile latencies 0.95d0)
                     :p99-us (quantile latencies 0.99d0)
                     :max-us (quantile latencies 0.9999d0)))))
      (stop-kernel kernel :timeout 5))))

(defun bench-cancel-wakeup (trials)
  "Measure cancel! -> settled latency for blocked `wait' jobs and `exec' poll(2) jobs."
  (let* ((events (lispm-kernel/csp:make-mbox :name "cancel-events"))
         (kernel (start-kernel
                  (lambda (lines)
                    (dolist (line (if (listp lines) lines (list lines)))
                      (let ((msg (lispm-kernel/wire:read-message line)))
                        (when (consp msg)
                          (lispm-kernel/csp:mbox-send events (cons (now-us) msg))))))
                  :cpu-workers 2 :io-workers 4 :subworkers 2))
         (gate-latencies (make-array trials :element-type 'double-float :fill-pointer 0))
         (poll-latencies (make-array (min 50 trials) :element-type 'double-float :fill-pointer 0)))
    (unwind-protect
         (progn
           ;; 1. In-memory CSP gate cancellation (`wait' job emitting 1 chunk when started)
           (loop for id from 1 to trials
                 do (handle-line
                     kernel
                     (format nil "(submit ~D wait (:chunks 1 :milliseconds 30000) :owner 1 :generation ~D :priority 0)"
                             id id))
                    (loop
                      (multiple-value-bind (ev ok) (lispm-kernel/csp:mbox-recv events :timeout 5)
                        (unless ok (error "Timeout waiting for chunk"))
                        (when (and (eq (first (cdr ev)) :chunk) (= (second (cdr ev)) id))
                          (return))))
                    (sleep 0.0005)
                    (let ((t-cancel (now-us)))
                      (handle-line kernel (format nil "(cancel ~D)" id))
                      (loop
                        (multiple-value-bind (ev ok) (lispm-kernel/csp:mbox-recv events :timeout 5)
                          (unless ok (error "Timeout waiting for cancel done"))
                          (when (and (eq (first (cdr ev)) :done) (= (second (cdr ev)) id))
                            (vector-push (- (car ev) t-cancel) gate-latencies)
                            (return))))))
           ;; 2. Subprocess poll(2) wakeup-pipe cancellation (`/bin/sh -c "printf 'ready\n'; sleep 30"`)
           (loop for i from 1 to (min 50 trials)
                 for id = (+ 10000 i)
                 do (handle-line
                     kernel
                     (format nil "(submit ~D exec (:program \"/bin/sh\" :args (\"-c\" \"printf 'ready\\\\n'; sleep 30\")) :owner 2 :generation ~D :priority 0)"
                             id i))
                    (loop
                      (multiple-value-bind (ev ok) (lispm-kernel/csp:mbox-recv events :timeout 5)
                        (unless ok (error "Timeout waiting for exec stdout chunk"))
                        (when (and (eq (first (cdr ev)) :chunk) (= (second (cdr ev)) id))
                          (return))))
                    (sleep 0.001)
                    (let ((t-cancel (now-us)))
                      (handle-line kernel (format nil "(cancel ~D)" id))
                      (loop
                        (multiple-value-bind (ev ok) (lispm-kernel/csp:mbox-recv events :timeout 5)
                          (unless ok (error "Timeout waiting for exec cancel done"))
                          (when (and (eq (first (cdr ev)) :done) (= (second (cdr ev)) id))
                            (vector-push (/ (- (car ev) t-cancel) 1000.0d0) poll-latencies)
                            (return))))))
           (list :gate-trials trials
                 :gate-p50-us (quantile gate-latencies 0.50d0)
                 :gate-p95-us (quantile gate-latencies 0.95d0)
                 :gate-p99-us (quantile gate-latencies 0.99d0)
                 :gate-max-us (quantile gate-latencies 0.9999d0)
                 :poll-trials (length poll-latencies)
                 :poll-p50-ms (quantile poll-latencies 0.50d0)
                 :poll-p95-ms (quantile poll-latencies 0.95d0)
                 :poll-p99-ms (quantile poll-latencies 0.99d0)
                 :poll-max-ms (quantile poll-latencies 0.9999d0)))
      (stop-kernel kernel :timeout 5))))

(defun bench-credit-sink (&optional (bypass-trials 200))
  "Verify credit-sink enforces 4 MiB ceiling on 16 MiB chunk stream while 200 control messages bypass."
  (let* ((limit (* 4 1024 1024))
         (chunk-size 32768)
         (total-chunks 512) ; 16 MiB total
         (sink (lispm-kernel/csp:make-credit-sink :limit limit))
         (payload (make-string chunk-size :initial-element #\x))
         (producer-saturated (sb-concurrency:make-gate :name "prod-sat" :open nil))
         (bypass-samples (make-array bypass-trials :element-type 'double-float :fill-pointer 0))
         (producer
           (sb-thread:make-thread
            (lambda ()
              (dotimes (i total-chunks)
                (when (= i 130)
                  (sb-concurrency:open-gate producer-saturated))
                (lispm-kernel/csp:credit-sink-put-chunk sink payload))))))
    (sb-concurrency:wait-on-gate producer-saturated :timeout 5)
    (sleep 0.01)
    (let ((waiting-while-stalled (lispm-kernel/csp:credit-sink-waiting sink)))
      (dotimes (k bypass-trials)
        (let ((t0 (now-us)))
          (lispm-kernel/csp:credit-sink-put-control sink (format nil "(done ~D cancelled nil)" k))
          (vector-push (- (now-us) t0) bypass-samples)))
      (let ((received-msgs 0))
        (loop while (< received-msgs (+ bypass-trials total-chunks))
              do (let ((batch (lispm-kernel/csp:credit-sink-take sink)))
                   (incf received-msgs (length batch))))
        (sb-thread:join-thread producer :timeout 5)
        (let ((peak (lispm-kernel/csp:credit-sink-peak sink)))
          (lispm-kernel/csp:credit-sink-close sink)
          (list :limit-bytes limit
                :streamed-bytes (* total-chunks chunk-size)
                :waiting-while-stalled-bytes waiting-while-stalled
                :peak-queued-bytes peak
                :bypass-trials bypass-trials
                :bypass-p50-us (quantile bypass-samples 0.50d0)
                :bypass-p95-us (quantile bypass-samples 0.95d0)
                :bypass-p99-us (quantile bypass-samples 0.99d0)
                :bypass-max-us (quantile bypass-samples 0.9999d0)))))))

(defun write-microbench-json ()
  (let* ((c1 (bench-dispatch-concurrency 1 2000))
         (c4 (bench-dispatch-concurrency 4 2000))
         (c16 (bench-dispatch-concurrency 16 4000))
         (c64 (bench-dispatch-concurrency 64 4000))
         (cancel (bench-cancel-wakeup 200))
         (credit (bench-credit-sink))
         (out-path (merge-pathnames "data/csp-microbench.json" *paper-root*)))
    (with-open-file (s out-path :direction :output :if-exists :supersede)
      (format s "{~%")
      (format s "  \"dispatch\": [~%")
      (loop for item in (list c1 c4 c16 c64)
            for idx from 0
            do (format s "    {\"concurrency\": ~D, \"requests\": ~D, \"throughput_rps\": ~D, \"p50_us\": ~,2F, \"p95_us\": ~,2F, \"p99_us\": ~,2F, \"max_us\": ~,2F}~A~%"
                       (getf item :concurrency) (getf item :requests) (getf item :throughput-rps)
                       (getf item :p50-us) (getf item :p95-us) (getf item :p99-us) (getf item :max-us)
                       (if (< idx 3) "," "")))
      (format s "  ],~%")
      (format s "  \"cancel\": {\"gate_trials\": ~D, \"gate_p50_us\": ~,2F, \"gate_p95_us\": ~,2F, \"gate_p99_us\": ~,2F, \"gate_max_us\": ~,2F, \"poll_trials\": ~D, \"poll_p50_ms\": ~,3F, \"poll_p95_ms\": ~,3F, \"poll_p99_ms\": ~,3F, \"poll_max_ms\": ~,3F},~%"
              (getf cancel :gate-trials) (getf cancel :gate-p50-us) (getf cancel :gate-p95-us)
              (getf cancel :gate-p99-us) (getf cancel :gate-max-us)
              (getf cancel :poll-trials) (getf cancel :poll-p50-ms) (getf cancel :poll-p95-ms)
              (getf cancel :poll-p99-ms) (getf cancel :poll-max-ms))
      (format s "  \"credit_sink\": {\"limit_bytes\": ~D, \"streamed_bytes\": ~D, \"stalled_bytes\": ~D, \"peak_bytes\": ~D, \"bypass_trials\": ~D, \"bypass_p50_us\": ~,2F, \"bypass_p95_us\": ~,2F, \"bypass_p99_us\": ~,2F, \"bypass_max_us\": ~,2F}~%"
              (getf credit :limit-bytes) (getf credit :streamed-bytes)
              (getf credit :waiting-while-stalled-bytes) (getf credit :peak-queued-bytes)
              (getf credit :bypass-trials) (getf credit :bypass-p50-us)
              (getf credit :bypass-p95-us) (getf credit :bypass-p99-us) (getf credit :bypass-max-us))
      (format s "}~%"))
    (format t "~&Wrote ~A~%" out-path)))

(write-microbench-json)
(stop-background-helpers)
(uiop:quit 0)
