(in-package #:protobuf-protocol/tests)

(defclass mock-backend (protobuf-protocol:protobuf-backend) ())

(defmethod protobuf-protocol:backend-encode-message ((backend mock-backend) message &key stream)
  (let ((octets (babel:string-to-octets (etypecase message
                                          (string message)
                                          (symbol (string message)))
                                        :encoding :utf-8)))
    (if stream
        (progn (write-sequence octets stream) (values))
        octets)))

(defmethod protobuf-protocol:backend-decode-message ((backend mock-backend) source message-class &key)
  (declare (ignore message-class))
  (let ((octets (etypecase source
                  ((vector (unsigned-byte 8)) source)
                  (stream
                   (let ((out (make-array 0 :element-type '(unsigned-byte 8)
                                            :adjustable t :fill-pointer 0)))
                     (loop for b = (read-byte source nil :eof)
                           until (eq b :eof)
                           do (vector-push-extend b out))
                     out)))))
    (babel:octets-to-string octets :encoding :utf-8)))

(defmethod protobuf-protocol:backend-load-schema ((backend mock-backend) source &key)
  (list :loaded source))

(defun with-mock (fn)
  (let ((protobuf-protocol:*protobuf-backend* (make-instance 'mock-backend)))
    (funcall fn)))

(defun slurp-octets (path)
  (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
    (let ((buf (make-array (file-length in) :element-type '(unsigned-byte 8))))
      (read-sequence buf in)
      buf)))

(deftest no-backend-signals
  (let ((protobuf-protocol:*protobuf-backend* nil))
    (ok (signals (protobuf-protocol:encode-message "x")
                 'protobuf-protocol:protobuf-error))))

(deftest encode-decode-octets
  (with-mock
    (lambda ()
      (let ((octets (protobuf-protocol:encode-to-octets "hello")))
        (ok (typep octets '(vector (unsigned-byte 8))))
        (ok (equal "hello" (protobuf-protocol:decode-octets octets 'string)))))))

(deftest encode-to-stream
  (with-mock
    (lambda ()
      (uiop:with-temporary-file (:pathname path :prefix "pb-enc-")
        (with-open-file (out path :direction :output
                                  :element-type '(unsigned-byte 8)
                                  :if-exists :supersede)
          (protobuf-protocol:encode-message "ab" :stream out))
        (ok (equalp #(97 98) (slurp-octets path)))))))

(deftest load-schema-delegates
  (with-mock
    (lambda ()
      (ok (equal '(:loaded "ping.lisp")
                 (protobuf-protocol:load-schema "ping.lisp"))))))

(deftest serdes-register
  (ok (serdes-protocol:find-backend :protobuf))
  (ok (serdes-protocol:find-backend :wkt)))

(deftest wkt-without-backend-signals
  (let ((protobuf-protocol:*protobuf-backend* nil))
    (ok (signals (protobuf-protocol:lisp-to-wkt (make-hash-table))
                 'protobuf-protocol:protobuf-error))
    (ok (signals (protobuf-protocol:encode-wkt "x")
                 'protobuf-protocol:protobuf-error))))

(deftest serdes-roundtrip
  (with-mock
    (lambda ()
      (let ((protobuf-protocol:*protobuf-message-class* 'string))
        (let ((octets (serdes-protocol:encode "hi" :format :protobuf)))
          (ok (typep octets '(vector (unsigned-byte 8))))
          (ok (equal "hi" (serdes-protocol:decode octets :format :protobuf))))))))

(deftest serdes-decode-needs-class
  (with-mock
    (lambda ()
      (let ((protobuf-protocol:*protobuf-message-class* nil))
        (ok (signals (serdes-protocol:decode #(104 105) :format :protobuf)
                     'serdes-protocol:serdes-decode-error))))))

(deftest serdes-decode-plist
  (with-mock
    (lambda ()
      (let ((octets (protobuf-protocol:encode-to-octets "z")))
        (ok (equal "z" (serdes-protocol:decode (list :class 'string :octets octets)
                                               :format :protobuf)))))))

(deftest length-delimited-stream
  (with-mock
    (lambda ()
      (let ((protobuf-protocol:*protobuf-message-class* 'string))
        (uiop:with-temporary-file (:pathname path :prefix "pb-ld-")
          (with-open-file (out path :direction :output
                                    :element-type '(unsigned-byte 8)
                                    :if-exists :supersede)
            (let ((s (serdes-protocol:make-output-stream
                      out :format :protobuf :element-type '(unsigned-byte 8))))
              (serdes-protocol:stream-encode-value s "abc")
              (serdes-protocol:stream-encode-value s "xy")))
          (with-open-file (in path :direction :input :element-type '(unsigned-byte 8))
            (let ((s (serdes-protocol:make-input-stream
                      in :format :protobuf :element-type '(unsigned-byte 8))))
              (ok (equal "abc" (serdes-protocol:stream-decode-value s)))
              (ok (equal "xy" (serdes-protocol:stream-decode-value s)))
              (ok (eq :eof (serdes-protocol:stream-decode-value s))))))))))

;;; Octet ranges (grpc-backend-http2#12): decode a frame straight out of a
;;; larger body.

(defclass range-mock-backend (mock-backend)
  ((seen :initform nil :accessor range-mock-seen)))

(defmethod protobuf-protocol:backend-decodes-octet-ranges-p ((backend range-mock-backend))
  t)

(defmethod protobuf-protocol:backend-decode-message ((backend range-mock-backend) source message-class
                                                     &key (start 0) end)
  (declare (ignore message-class))
  (push (list start end) (range-mock-seen backend))
  (babel:octets-to-string source :start start :end end :encoding :utf-8))

(defun %body (string)
  "STRING's octets in an adjustable vector with a fill pointer, like an HTTP/2 body."
  (let* ((octets (babel:string-to-octets string :encoding :utf-8))
         (body (make-array (* 2 (length octets)) :element-type '(unsigned-byte 8)
                                                 :adjustable t :fill-pointer (length octets))))
    (replace body octets)
    body))

(deftest decode-range-in-place
  (let ((protobuf-protocol:*protobuf-backend* (make-instance 'range-mock-backend))
        (body (%body "xxhelloyy")))
    (ok (equal "hello" (protobuf-protocol:decode-octets body 'string :start 2 :end 7)))
    (ok (equal '((2 7)) (range-mock-seen protobuf-protocol:*protobuf-backend*)))
    (ok (equal "helloyy" (protobuf-protocol:decode-message body 'string :start 2)))
    ;; the whole vector is a plain call, without keys
    (ok (equal "xxhelloyy" (protobuf-protocol:decode-octets body 'string :start 0 :end 9)))
    ;; newest first; the whole-vector call came without keys
    (ok (equal '((0 nil) (2 9) (2 7))
               (range-mock-seen protobuf-protocol:*protobuf-backend*)))))

(deftest decode-range-copies-for-old-backends
  ;; MOCK-BACKEND takes no :start / :end: the protocol hands it a copy.
  (with-mock
    (lambda ()
      (ok (not (protobuf-protocol:backend-decodes-octet-ranges-p
                protobuf-protocol:*protobuf-backend*)))
      (ok (equal "hello" (protobuf-protocol:decode-octets (%body "xxhelloyy") 'string
                                                          :start 2 :end 7))))))

(deftest decode-range-bad-bounds
  (with-mock
    (lambda ()
      (let ((body (%body "abc")))
        (ok (signals (protobuf-protocol:decode-octets body 'string :start 2 :end 9)
                     'protobuf-protocol:protobuf-decode-error))
        (ok (signals (protobuf-protocol:decode-octets body 'string :start 3 :end 2)
                     'protobuf-protocol:protobuf-decode-error))
        (ok (signals (protobuf-protocol:decode-octets body 'string :start -1)
                     'protobuf-protocol:protobuf-decode-error))
        (ok (signals (protobuf-protocol:decode-message (make-string-input-stream "x")
                                                       'string :start 1)
                     'protobuf-protocol:protobuf-decode-error))))))

;;; .proto sources go through schema-protocol-proto, then BACKEND-DEFINE-SCHEMA.

(defclass proto-mock-backend (mock-backend) ())

(defmethod protobuf-protocol:backend-define-schema ((backend proto-mock-backend) files &key)
  (list :files files))

(deftest load-schema-proto
  (let ((protobuf-protocol:*protobuf-backend* (make-instance 'proto-mock-backend))
        (dir (asdf:system-relative-pathname "protobuf-protocol" "tests/fixtures/")))
    (testing "a .proto file: imports first"
      (ok (equal '(:files ("base.proto" "user.proto"))
                 (protobuf-protocol:load-schema (merge-pathnames "user.proto" dir)))))
    (testing "a namestring and .proto text"
      (ok (equal '(:files ("base.proto" "user.proto"))
                 (protobuf-protocol:load-schema (namestring (merge-pathnames "user.proto" dir)))))
      (ok (equal '(:files ("<string>"))
                 (protobuf-protocol:load-schema "syntax = \"proto3\"; message Ping { int32 n = 1; }"))))
    (testing "parse errors: protobuf-schema-error, the parser's error as cause"
      (let ((c (handler-case (protobuf-protocol:load-schema "message Ping { int32 n = ; }")
                 (protobuf-protocol:protobuf-schema-error (e) e))))
        (ok (typep c 'protobuf-protocol:protobuf-schema-error))
        (ok (typep (protobuf-protocol:protobuf-error-cause c) 'schema-protocol-proto:proto-schema-error))))
    (testing "other sources still go to backend-load-schema"
      (ok (signals (protobuf-protocol:load-schema "ping.lisp" :backend (make-instance 'protobuf-protocol:protobuf-backend))
                   'protobuf-protocol:protobuf-schema-error)))))

(deftest load-schema-missing-proto
  (let* ((protobuf-protocol:*protobuf-backend* (make-instance 'proto-mock-backend))
         (c (handler-case (protobuf-protocol:load-schema #p"/nonexistent/dir/ping.proto")
              (protobuf-protocol:protobuf-schema-error (e) e))))
    (ok (typep c 'protobuf-protocol:protobuf-schema-error))
    (ok (typep (protobuf-protocol:protobuf-error-cause c) 'file-error) "cause: the file-error")))
