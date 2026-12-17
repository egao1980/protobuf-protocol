(in-package #:protobuf-protocol)

(define-condition protobuf-error (error)
  ((message :initarg :message :reader protobuf-error-message :initform nil)
   (cause :initarg :cause :reader protobuf-error-cause :initform nil
          :documentation "The condition this one wraps, if any."))
  (:report (lambda (c s)
             (format s "protobuf error~@[: ~a~]" (protobuf-error-message c)))))

(define-condition protobuf-encode-error (protobuf-error) ())

(define-condition protobuf-decode-error (protobuf-error) ())

(define-condition protobuf-schema-error (protobuf-error) ())

(define-condition protobuf-limit-error (protobuf-error) ()
  (:documentation "Input over a size limit. See PROTOBUF-DECODE-LIMIT-ERROR."))

(define-condition protobuf-decode-limit-error (protobuf-decode-error protobuf-limit-error)
  ((limit :initarg :limit :reader protobuf-limit-error-limit :initform nil
          :documentation "Which limit: :MAX-MESSAGE-SIZE.")
   (value :initarg :value :reader protobuf-limit-error-value :initform nil
          :documentation "The limit in force."))
  (:documentation "A decode input exceeds a limit (see *PROTOBUF-MAX-MESSAGE-SIZE*).
A PROTOBUF-DECODE-ERROR and a PROTOBUF-LIMIT-ERROR. Signalled with a
USE-VALUE restart that puts a value in place of the message over the limit
and goes on after it."))
