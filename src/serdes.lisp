(in-package #:protobuf-protocol)

;;; serdes-protocol implementor for :protobuf. Octets ↔ proto message.

(defclass protobuf-serdes-backend (serdes-protocol:serdes-backend) ())

(defvar *protobuf-max-message-size* (* 64 1024 1024)
  "Largest length prefix the :protobuf / :wkt streams accept, in octets, or
NIL for no limit. Past it STREAM-DECODE-VALUE signals
PROTOBUF-DECODE-LIMIT-ERROR before it reads the body. The default, 64 MiB,
is protobuf-java's former CodedInputStream size limit. The body is read as
it arrives, so a prefix larger than the input never allocates its size.")

(defclass protobuf-binary-input-stream (serdes-protocol:serdes-binary-input-stream) ())

(defclass protobuf-binary-output-stream (serdes-protocol:serdes-binary-output-stream) ())

(defun make-protobuf-serdes-backend ()
  (make-instance 'protobuf-serdes-backend))

(defun %coerce-octets (source)
  (etypecase source
    ((vector (unsigned-byte 8)) source)
    (array
     (if (and (not (stringp source))
              (every (lambda (b) (typep b '(unsigned-byte 8))) source))
         (coerce source '(vector (unsigned-byte 8)))
         (error 'protobuf-decode-error
                :message "serdes :protobuf decode needs octets")))
    (stream source)))

(defun %message-class-for-decode (source)
  (or *protobuf-message-class*
      (when (and (consp source) (keywordp (car source)))
        (getf source :class))
      (error 'protobuf-decode-error
             :message "*protobuf-message-class* is nil — bind it or pass (:class TYPE :octets OCTETS)")))

(defun %payload-for-decode (source)
  (if (and (consp source) (keywordp (car source)))
      (or (getf source :octets) (getf source :data))
      source))

(defmethod serdes-protocol:backend-encode ((backend protobuf-serdes-backend) value &key stream)
  (declare (ignore backend))
  (encode-message value :stream stream))

(defmethod serdes-protocol:backend-decode ((backend protobuf-serdes-backend) source &key)
  (declare (ignore backend))
  (decode-message (%coerce-octets (%payload-for-decode source))
                  (%message-class-for-decode source)))

(defmethod serdes-protocol:backend-make-input-stream ((backend protobuf-serdes-backend)
                                                      underlying
                                                      &key (element-type '(unsigned-byte 8)))
  (unless (equal element-type '(unsigned-byte 8))
    (error 'protobuf-error
           :message (format nil "protobuf streams are binary, got ~S" element-type)))
  (make-instance 'protobuf-binary-input-stream
                 :underlying underlying
                 :backend backend))

(defmethod serdes-protocol:backend-make-output-stream ((backend protobuf-serdes-backend)
                                                       underlying
                                                       &key (element-type '(unsigned-byte 8)))
  (unless (equal element-type '(unsigned-byte 8))
    (error 'protobuf-error
           :message (format nil "protobuf streams are binary, got ~S" element-type)))
  (make-instance 'protobuf-binary-output-stream
                 :underlying underlying
                 :backend backend))

(defun %write-u32be (stream n)
  (write-byte (ldb (byte 8 24) n) stream)
  (write-byte (ldb (byte 8 16) n) stream)
  (write-byte (ldb (byte 8 8) n) stream)
  (write-byte (ldb (byte 8 0) n) stream))

(defun %read-u32be (stream)
  (let ((b0 (read-byte stream nil :eof)))
    (when (eq b0 :eof)
      (return-from %read-u32be :eof))
    (let ((b1 (read-byte stream nil :eof))
          (b2 (read-byte stream nil :eof))
          (b3 (read-byte stream nil :eof)))
      (when (or (eq b1 :eof) (eq b2 :eof) (eq b3 :eof))
        (error 'protobuf-decode-error :message "truncated length prefix"))
      (logior (ash b0 24) (ash b1 16) (ash b2 8) b3))))

(defconstant +frame-chunk+ 65536
  "Octets read per step from a length-delimited frame body.")

(defun %skip-octets (in n)
  "Read and drop N octets of IN, a chunk at a time."
  (let ((buf (make-array (min n +frame-chunk+) :element-type '(unsigned-byte 8))))
    (loop while (plusp n)
          do (let* ((want (min n (length buf)))
                    (got (read-sequence buf in :end want)))
               (when (< got want)
                 (error 'protobuf-decode-error
                        :message "truncated length-delimited message"))
               (decf n got)))))

(defun %read-body (in len)
  "LEN octets of IN. The buffer grows with the octets that arrive, so a prefix
larger than the input never allocates its size."
  (let ((buf (make-array (min len +frame-chunk+) :element-type '(unsigned-byte 8)))
        (filled 0))
    (loop while (< filled len)
          do (when (= filled (length buf))
               (let ((bigger (make-array (min len (* 2 (length buf)))
                                         :element-type '(unsigned-byte 8))))
                 (replace bigger buf)
                 (setf buf bigger)))
             (let ((got (read-sequence buf in :start filled
                                              :end (min len (length buf)))))
               (when (= got filled)
                 (error 'protobuf-decode-error
                        :message "truncated length-delimited message"))
               (setf filled got)))
    buf))

(defun %read-frame (in max-message-size decode)
  "Read one length-prefixed frame of IN and call DECODE on its octets, or
return :EOF at end of input. A prefix over MAX-MESSAGE-SIZE signals
PROTOBUF-DECODE-LIMIT-ERROR with a USE-VALUE restart (the value in place of
the message, its octets skipped)."
  (check-type max-message-size (or null (integer 0)))
  (let ((len (%read-u32be in)))
    (cond ((eq len :eof) :eof)
          ((and max-message-size (> len max-message-size))
           (restart-case
               (error 'protobuf-decode-limit-error
                      :limit :max-message-size :value max-message-size
                      :message (format nil "length prefix ~d over max-message-size ~d"
                                       len max-message-size))
             (use-value (value)
               :report "Use a value in place of the message over the limit."
               :interactive (lambda ()
                              (format *query-io* "Value (read with CL:READ): ")
                              (force-output *query-io*)
                              (list (read *query-io*)))
               (%skip-octets in len)
               value)))
          (t (funcall decode (%read-body in len))))))

(defmethod serdes-protocol:stream-encode-value ((stream protobuf-binary-output-stream) value &key)
  (let* ((octets (encode-message value))
         (out (serdes-protocol:underlying-stream stream)))
    (%write-u32be out (length octets))
    (write-sequence octets out)
    value))

(defmethod serdes-protocol:stream-decode-value ((stream protobuf-binary-input-stream)
                                                &key (max-message-size *protobuf-max-message-size*))
  "Next length-prefixed message, or :EOF. MAX-MESSAGE-SIZE (default
*PROTOBUF-MAX-MESSAGE-SIZE*; NIL: no limit) bounds the length prefix."
  (%read-frame (serdes-protocol:underlying-stream stream) max-message-size
               (lambda (octets)
                 (decode-message octets (%message-class-for-decode nil)))))

(defun use-protobuf-serdes-backend ()
  "Register :protobuf with serdes-protocol. Does not change *SERDES-FORMAT*."
  (let ((backend (make-protobuf-serdes-backend)))
    (serdes-protocol:register-format :protobuf backend)
    backend))

;;; :wkt — JSON document as google.protobuf.Value. Same length-prefixed
;;; framing as :protobuf; the payload is always a Value, so decode does not
;;; need *protobuf-message-class*.

(defclass wkt-serdes-backend (protobuf-serdes-backend) ())

(defclass wkt-binary-input-stream (protobuf-binary-input-stream) ())

(defclass wkt-binary-output-stream (protobuf-binary-output-stream) ())

(defun make-wkt-serdes-backend ()
  (make-instance 'wkt-serdes-backend))

(defmethod serdes-protocol:backend-encode ((backend wkt-serdes-backend) value &key stream)
  (declare (ignore backend))
  (encode-wkt value :stream stream))

(defmethod serdes-protocol:backend-decode ((backend wkt-serdes-backend) source &key)
  (declare (ignore backend))
  (decode-wkt (%coerce-octets (%payload-for-decode source))))

(defmethod serdes-protocol:backend-make-input-stream ((backend wkt-serdes-backend)
                                                      underlying
                                                      &key (element-type '(unsigned-byte 8)))
  (unless (equal element-type '(unsigned-byte 8))
    (error 'protobuf-error
           :message (format nil "wkt streams are binary, got ~S" element-type)))
  (make-instance 'wkt-binary-input-stream
                 :underlying underlying
                 :backend backend))

(defmethod serdes-protocol:backend-make-output-stream ((backend wkt-serdes-backend)
                                                       underlying
                                                       &key (element-type '(unsigned-byte 8)))
  (unless (equal element-type '(unsigned-byte 8))
    (error 'protobuf-error
           :message (format nil "wkt streams are binary, got ~S" element-type)))
  (make-instance 'wkt-binary-output-stream
                 :underlying underlying
                 :backend backend))

(defmethod serdes-protocol:stream-encode-value ((stream wkt-binary-output-stream) value &key)
  (let* ((octets (encode-wkt value))
         (out (serdes-protocol:underlying-stream stream)))
    (%write-u32be out (length octets))
    (write-sequence octets out)
    value))

(defmethod serdes-protocol:stream-decode-value ((stream wkt-binary-input-stream)
                                                &key (max-message-size *protobuf-max-message-size*))
  "Next length-prefixed Value, or :EOF. MAX-MESSAGE-SIZE as for :protobuf."
  (%read-frame (serdes-protocol:underlying-stream stream) max-message-size
               #'decode-wkt))

(defun use-wkt-serdes-backend ()
  "Register :wkt with serdes-protocol. Does not change *SERDES-FORMAT*."
  (let ((backend (make-wkt-serdes-backend)))
    (serdes-protocol:register-format :wkt backend)
    backend))

(use-protobuf-serdes-backend)
(use-wkt-serdes-backend)
