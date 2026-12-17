(defpackage #:protobuf-protocol
  (:use #:cl)
  (:nicknames #:stack-protobuf)
  (:export #:protobuf-error
           #:protobuf-encode-error
           #:protobuf-decode-error
           #:protobuf-schema-error
           #:protobuf-error-message
           #:protobuf-backend
           #:*protobuf-backend*
           #:*protobuf-message-class*
           #:encode-message
           #:decode-message
           #:encode-to-octets
           #:decode-octets
           #:load-schema
           #:backend-encode-message
           #:backend-decode-message
           #:backend-decodes-octet-ranges-p
           #:backend-load-schema
           #:backend-lisp-to-wkt
           #:backend-wkt-to-lisp
           #:backend-wkt-value-class
           #:lisp-to-wkt
           #:wkt-to-lisp
           #:encode-wkt
           #:decode-wkt
           #:protobuf-serdes-backend
           #:wkt-serdes-backend
           #:use-protobuf-serdes-backend
           #:use-wkt-serdes-backend
           #:backend-define-schema
           #:protobuf-error-cause
           #:protobuf-limit-error
           #:protobuf-decode-limit-error
           #:protobuf-limit-error-limit
           #:protobuf-limit-error-value
           #:*protobuf-max-message-size*))

(in-package #:protobuf-protocol)
