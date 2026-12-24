(defsystem "protobuf-protocol"
  :version "0.5.0"
  :description "CLOS protobuf / serdes :protobuf and :wkt protocol for cl-stack"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ("serdes-protocol" (:version "schema-protocol" "0.3.1")
               (:version "schema-protocol-proto" "0.3.0"))
  :properties (:cl-repo (:ci (:with ("dissect"))))
  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "conditions")
               (:file "protocol")
               (:file "serdes"))
  :in-order-to ((test-op (test-op "protobuf-protocol/tests"))))

(defsystem "protobuf-protocol/tests"
  :depends-on ("protobuf-protocol" (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "protocol-test")
               (:file "limits-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
