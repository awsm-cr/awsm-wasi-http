;; Passes every request on, to whoever the host lets it reach.
(component
  (import "wasi:http/types@0.3.0" (instance $types
    (type $error' (variant (case "DNS-timeout") (case "HTTP-request-denied") (case "internal-error" (option string))))
    (export "error-code" (type $error (eq $error')))
    (export "request" (type $request (sub resource)))
    (export "response" (type $response (sub resource)))))
  (alias export $types "error-code" (type $error))
  (alias export $types "request" (type $request))
  (alias export $types "response" (type $response))
  (import "wasi:http/handler@0.3.0" (instance $handler
    (alias outer 1 $error (type $outer-error))
    (export "error-code" (type $error (eq $outer-error)))
    (alias outer 1 $request (type $outer-request))
    (export "request" (type $request (eq $outer-request)))
    (alias outer 1 $response (type $outer-response))
    (export "response" (type $response (eq $outer-response)))
    (export "handle" (func async (param "request" (own $request)) (result (result (own $response) (error $error)))))))
  (export "wasi:http/handler@0.3.0" (instance $handler)))
