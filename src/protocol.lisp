(in-package #:protobuf-protocol)

;;; CLOS protobuf message GFs. Values are backend proto classes (cl-protobufs),
;;; not a parallel DOM. Octets first — SSE/gRPC want bytes.

(defclass protobuf-backend (serdes-protocol:serdes-backend) ())

(defvar *protobuf-backend* nil
  "Current protobuf backend. Load protobuf-backend-cl-protobufs to bind.")

(defvar *protobuf-message-class* nil
  "Default message class for serdes:decode / stream-decode-value when :format :protobuf.")

(defgeneric backend-encode-message (backend message &key stream)
  (:documentation "Encode MESSAGE to octets, or write octets to STREAM."))

(defgeneric backend-decode-message (backend source message-class &key)
  (:documentation "Decode SOURCE (octets or binary stream) as MESSAGE-CLASS.
A backend whose BACKEND-DECODES-OCTET-RANGES-P is true also accepts
:START and :END, bounding indices into an octet SOURCE, and decodes
SOURCE[START, END) in place. DECODE-MESSAGE passes them only to such a
backend and only for a proper sub-range. They are not in this lambda list,
so methods written before ranges existed stay congruent."))

(defgeneric backend-decodes-octet-ranges-p (backend)
  (:documentation "True when BACKEND-DECODE-MESSAGE on BACKEND accepts :START / :END
for an octet source. Otherwise DECODE-MESSAGE copies the sub-range first.")
  (:method ((backend t))
    (declare (ignore backend))
    nil))

(defgeneric backend-load-schema (backend source &key)
  (:documentation "Load a compiled schema (generated .lisp or ASDF system).
   Does not shell out to protoc."))

(defmethod backend-encode-message ((backend protobuf-backend) message &key stream)
  (declare (ignore message stream))
  (error 'protobuf-encode-error
         :message "backend-encode-message not implemented"))

(defmethod backend-decode-message ((backend protobuf-backend) source message-class &key)
  (declare (ignore source message-class))
  (error 'protobuf-decode-error
         :message "backend-decode-message not implemented"))

(defmethod backend-load-schema ((backend protobuf-backend) source &key)
  (declare (ignore source))
  (error 'protobuf-schema-error
         :message "backend-load-schema not implemented"))

(defgeneric backend-define-schema (backend files &key)
  (:documentation "Define messages for parsed .proto FILES: names that
   schema-protocol-proto:find-proto-file knows, imports first. Types are
   schema-protocol classes with :proto annotations (find-proto-class).
   Returns the defined message types."))

(defmethod backend-define-schema ((backend protobuf-backend) files &key)
  (declare (ignore files))
  (error 'protobuf-schema-error
         :message "backend-define-schema not implemented"))

(defun %ensure-backend (&optional (backend *protobuf-backend*))
  (or backend
      (error 'protobuf-error
             :message "*protobuf-backend* is nil — load protobuf-backend-cl-protobufs")))

(defun encode-message (message &key stream (backend *protobuf-backend*))
  "Encode MESSAGE via BACKEND. Returns octets unless STREAM is given."
  (backend-encode-message (%ensure-backend backend) message :stream stream))

(defun %octet-range (source start end)
  "Validate START / END against an octet SOURCE. Returns the effective END."
  (unless (and (vectorp source) (not (stringp source)))
    (error 'protobuf-decode-error
           :message (format nil ":start / :end need an octet vector source, got ~S"
                            (type-of source))))
  (let* ((len (length source))
         (end (or end len)))
    (unless (and (typep start 'fixnum) (typep end 'fixnum) (<= 0 start end len))
      (error 'protobuf-decode-error
             :message (format nil "octet range [~S, ~S) outside a source of length ~D"
                              start end len)))
    end))

(defun decode-message (source message-class &key (start 0) end (backend *protobuf-backend*))
  "Decode SOURCE (octets or binary stream) as MESSAGE-CLASS.
   START / END bound the octets of SOURCE to decode (default: all of it).
   A backend that decodes ranges reads them in place; otherwise the range is
   copied first. A range into a buffer that later grows (an HTTP/2 body) is
   only valid until the next append: decode before that."
  (let ((b (%ensure-backend backend)))
    (if (and (eql start 0) (null end))
        (backend-decode-message b source message-class)
        (let ((end (%octet-range source start end)))
          (cond
            ((and (zerop start) (= end (length source)))
             (backend-decode-message b source message-class))
            ((backend-decodes-octet-ranges-p b)
             (backend-decode-message b source message-class :start start :end end))
            (t
             (backend-decode-message b (subseq source start end) message-class)))))))

(defun encode-to-octets (message &key (backend *protobuf-backend*))
  "Encode MESSAGE to an (unsigned-byte 8) vector."
  (let ((encoded (encode-message message :backend backend)))
    (if (and (vectorp encoded) (not (stringp encoded)))
        encoded
        (error 'protobuf-encode-error
               :message "backend did not return octets"))))

(defun decode-octets (octets message-class &key (start 0) end (backend *protobuf-backend*))
  "Decode OCTETS[START, END) as MESSAGE-CLASS (default: all of OCTETS)."
  (decode-message octets message-class :start start :end end :backend backend))

(defun load-schema (source &key (backend *protobuf-backend*) import-paths)
  "Load a schema. SOURCE:
   - a .proto file (pathname or namestring ending in .proto) or .proto text
     (a string with a brace): parsed by schema-protocol-proto, no protoc;
     IMPORT-PATHS are searched for its imports (the file's directory too).
     The backend defines messages for it and its imports (BACKEND-DEFINE-SCHEMA);
     returns what that returns, the defined message types. A .proto that does
     not parse or cannot be read is a PROTOBUF-SCHEMA-ERROR whose cause is the
     parser's error or the FILE-ERROR.
   - a generated .lisp pathname or ASDF system name: BACKEND-LOAD-SCHEMA."
  (let ((backend (%ensure-backend backend))
        (proto (%proto-source source)))
    (if proto
        (multiple-value-bind (main all)
            (handler-case
                (schema-protocol:parse-schema proto :format :proto :import-paths import-paths)
              ((or schema-protocol:schema-error file-error) (e)
                (error 'protobuf-schema-error :message (princ-to-string e) :cause e)))
          (declare (ignore all))
          (backend-define-schema
           backend
           (%proto-files-in-order (if (pathnamep proto)
                                      (file-namestring proto)
                                      (if main
                                          (schema-protocol:schema-annotation main :proto :file)
                                          "<string>")))))
        (backend-load-schema backend source))))

(defun %proto-source (source)
  "SOURCE as schema-protocol-proto input (pathname or text), or NIL when it
is not .proto."
  (flet ((proto-name-p (name)
           (let ((len (length name)))
             (and (>= len 6) (string-equal ".proto" name :start2 (- len 6))))))
    (typecase source
      (pathname (and (string-equal (pathname-type source) "proto") source))
      (string (cond ((find #\{ source) source)
                    ((proto-name-p source) (pathname source))))
      (t nil))))

(defun %proto-files-in-order (name)
  "Parsed file NAME and the parsed files it imports, imports first."
  (let ((seen '()))
    (labels ((visit (n)
               (unless (member n seen :test #'string=)
                 (let ((file (schema-protocol-proto:find-proto-file n)))
                   (when file
                     (dolist (imp (getf file :imports))
                       (visit (car imp)))
                     (push n seen))))))
      (visit name))
    (nreverse seen)))

;;; JSON-shaped Lisp ↔ google.protobuf.Value. The protocol owns the GF; the
;;; backend that has the WKT classes implements it. Decode of :wkt never needs
;;; *protobuf-message-class* — the class is always Value.

(defgeneric backend-wkt-value-class (backend)
  (:documentation "Lisp class of google.protobuf.Value for BACKEND.")
  (:method ((backend protobuf-backend))
    (declare (ignore backend))
    (error 'protobuf-error
           :message "backend does not implement WKT Value")))

(defgeneric backend-lisp-to-wkt (backend value)
  (:documentation "JSON-shaped Lisp VALUE → a WKT Value message.")
  (:method ((backend protobuf-backend) value)
    (declare (ignore value))
    (error 'protobuf-encode-error
           :message "backend-lisp-to-wkt not implemented")))

(defgeneric backend-wkt-to-lisp (backend message)
  (:documentation "WKT Value MESSAGE → JSON-shaped Lisp.")
  (:method ((backend protobuf-backend) message)
    (declare (ignore message))
    (error 'protobuf-decode-error
           :message "backend-wkt-to-lisp not implemented")))

(defun lisp-to-wkt (value &key (backend *protobuf-backend*))
  "JSON-shaped Lisp → WKT Value message."
  (backend-lisp-to-wkt (%ensure-backend backend) value))

(defun wkt-to-lisp (message &key (backend *protobuf-backend*))
  "WKT Value message → JSON-shaped Lisp."
  (backend-wkt-to-lisp (%ensure-backend backend) message))

(defun encode-wkt (value &key stream (backend *protobuf-backend*))
  "JSON-shaped Lisp → protobuf octets of a WKT Value (or write STREAM)."
  (encode-message (lisp-to-wkt value :backend backend)
                  :stream stream :backend backend))

(defun decode-wkt (source &key (backend *protobuf-backend*))
  "Protobuf octets (or stream) of a WKT Value → JSON-shaped Lisp."
  (let ((b (%ensure-backend backend)))
    (wkt-to-lisp (decode-message source (backend-wkt-value-class b) :backend b)
                 :backend b)))
