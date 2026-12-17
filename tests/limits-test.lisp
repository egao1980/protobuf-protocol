(in-package #:protobuf-protocol/tests)

;;; Length prefix of the :protobuf / :wkt streams (protobuf-protocol#11):
;;; the declared size is checked against :max-message-size and the body is
;;; read as it arrives, never allocated from the prefix alone.

(defun call-with-octet-stream (octets format fn)
  (uiop:with-temporary-file (:pathname path :prefix "pb-limit-")
    (with-open-file (out path :direction :output
                              :element-type '(unsigned-byte 8)
                              :if-exists :supersede)
      (write-sequence (coerce octets '(vector (unsigned-byte 8))) out))
    (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
      (funcall fn (serdes-protocol:make-input-stream
                   in :format format :element-type '(unsigned-byte 8))))))

(defun bytes-consed ()
  #+sbcl (sb-ext:get-bytes-consed)
  #-sbcl 0)

(defun bytes-and-seconds (fn)
  "Call FN; return the bytes consed (SBCL; 0 elsewhere) and the seconds
taken."
  (let ((bytes (bytes-consed))
        (start (get-internal-real-time)))
    (funcall fn)
    (values (- (bytes-consed) bytes)
            (/ (- (get-internal-real-time) start)
               internal-time-units-per-second))))

(defun decode-condition (octets format &rest keys)
  "The condition STREAM-DECODE-VALUE signals on OCTETS, the bytes it consed
and the seconds it took."
  (let ((condition nil) (bytes 0) (seconds 0))
    (call-with-octet-stream
     octets format
     (lambda (s)
       (setf (values bytes seconds)
             (bytes-and-seconds
              (lambda ()
                (handler-case (apply #'serdes-protocol:stream-decode-value s keys)
                  (error (e) (setf condition e))))))))
    (values condition bytes seconds)))

(deftest stream-prefix-over-limit
  (with-mock
    (lambda ()
      (let ((protobuf-protocol:*protobuf-message-class* 'string))
        (testing "08 00 00 00 (128 MiB) and ff ff ff ff: limit error, nothing allocated"
          ;; Warm up: the first signal in a fresh image fills CLOS caches (about 1 MB).
          (dolist (format '(:protobuf :wkt))
            (decode-condition #(8 0 0 0) format)
            (decode-condition #(1 0 0 0 65) format))
          (dolist (format '(:protobuf :wkt))
            (dolist (prefix '(#(8 0 0 0) #(255 255 255 255)))
              (multiple-value-bind (c bytes seconds) (decode-condition prefix format)
                (ok (typep c 'protobuf-protocol:protobuf-decode-limit-error))
                (ok (typep c 'protobuf-protocol:protobuf-decode-error))
                (ok (typep c 'protobuf-protocol:protobuf-limit-error))
                (ok (eq :max-message-size (protobuf-protocol:protobuf-limit-error-limit c)))
                (ok (eql protobuf-protocol:*protobuf-max-message-size*
                         (protobuf-protocol:protobuf-limit-error-value c)))
                (ok (< bytes 1000000))
                (ok (< seconds 2))))))
        (testing "a size under the limit with the bytes missing: truncated, little consed"
          (multiple-value-bind (c bytes seconds) (decode-condition #(1 0 0 0 65) :protobuf)
            (ok (typep c 'protobuf-protocol:protobuf-decode-error))
            (ok (not (typep c 'protobuf-protocol:protobuf-limit-error)))
            (ok (< bytes 1000000))
            (ok (< seconds 2))))))))

(deftest stream-max-message-size-option
  (with-mock
    (lambda ()
      (let ((protobuf-protocol:*protobuf-message-class* 'string)
            (frames #(0 0 0 3 97 98 99 0 0 0 2 120 121)))
        (testing "the keyword"
          (ok (typep (decode-condition frames :protobuf :max-message-size 2)
                     'protobuf-protocol:protobuf-decode-limit-error))
          (call-with-octet-stream
           frames :protobuf
           (lambda (s)
             (ok (equal "abc" (serdes-protocol:stream-decode-value s :max-message-size 3)))
             (ok (equal "xy" (serdes-protocol:stream-decode-value s :max-message-size nil))))))
        (testing "the special"
          (let ((protobuf-protocol:*protobuf-max-message-size* 2))
            (ok (typep (decode-condition frames :protobuf)
                       'protobuf-protocol:protobuf-decode-limit-error))))
        (testing "use-value: the value in place of the message, its bytes skipped"
          (let ((results
                  (call-with-octet-stream
                   frames :protobuf
                   (lambda (s)
                     (handler-bind ((protobuf-protocol:protobuf-limit-error
                                      (lambda (c) (use-value :too-big c))))
                       (list (serdes-protocol:stream-decode-value s :max-message-size 2)
                             (serdes-protocol:stream-decode-value s :max-message-size 2)
                             (serdes-protocol:stream-decode-value s)))))))
            (ok (equal '(:too-big "xy" :eof) results))))
        (testing "use-value on a truncated oversized message: decode error"
          (ok (signals
                  (call-with-octet-stream
                   #(0 0 0 9 1 2) :protobuf
                   (lambda (s)
                     (handler-bind ((protobuf-protocol:protobuf-limit-error
                                      (lambda (c) (use-value :too-big c))))
                       (serdes-protocol:stream-decode-value s :max-message-size 2))))
                  'protobuf-protocol:protobuf-decode-error)))))))
