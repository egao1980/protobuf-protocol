# protobuf-protocol

CLOS protobuf / serdes `:protobuf` and `:wkt` protocol for cl-stack.

Part of [cl-stack](https://github.com/egao1980/cl-stack) agent-wire
([brief](https://github.com/egao1980/cl-stack/blob/main/docs/capabilities/protobuf.md)).

Values are backend proto messages (cl-protobufs classes). Octets first.

```lisp
(asdf:load-system "protobuf-protocol")
(asdf:load-system "protobuf-backend-cl-protobufs")

(protobuf-protocol:encode-to-octets message)
(protobuf-protocol:decode-octets octets 'my-package:my-message)

(let ((protobuf-protocol:*protobuf-message-class* 'my-package:my-message))
  (serdes-protocol:encode message :format :protobuf)
  (serdes-protocol:decode octets :format :protobuf))
```

`decode-message` / `decode-octets` take `:start` / `:end` to decode a
sub-range of an octet vector, e.g. one gRPC frame inside an HTTP/2 body
(adjustable, with a fill pointer). A backend whose
`backend-decodes-octet-ranges-p` is true reads the range in place
(`backend-decode-message … :start :end`); other backends get a copy of the
range. A range into a growing buffer is valid only until its next append.

JSON-shaped Lisp (hash-tables, vectors, strings, numbers, `:null`) is
`google.protobuf.Value` via `lisp-to-wkt` / `wkt-to-lisp`. serdes `:wkt`
encodes that Value; stream encode is the same big-endian uint32 length
prefix as `:protobuf`. Decode of `:wkt` does not need
`*protobuf-message-class*`.

`load-schema` takes a `.proto` file or text (0.4.0), a generated `.lisp`, or
an ASDF system name. It never runs protoc:

```lisp
(protobuf-protocol:load-schema #p"protos/user.proto" :import-paths '(#p"protos/common/"))
;; => message types defined by the backend, imports first
```

- `.proto` goes through [schema-protocol-proto](https://github.com/egao1980/schema-protocol-proto) (`parse-schema … :format :proto`), then `backend-define-schema (backend files)` defines the messages. A file that does not parse is a `protobuf-schema-error`; `protobuf-error-cause` holds the parser's error (file, line, column).
- `.lisp` / system names go to `backend-load-schema` as before.

```
sbcl --load scripts/roundtrip.lisp
```

CI: canned [`cl-repository`](https://github.com/egao1980/cl-repository) (`test-system.yml` / `setup-client` + `ci`). Deps from `ghcr.io/egao1980/cl-systems`.

## License

MIT
