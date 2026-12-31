///|
fn make_event(
  http_method : @crescent.HttpMethod,
  headers : Map[String, String],
) -> @crescent.Event {
  {
    req: @crescent.HttpRequest(http_method, "/resource", headers, raw_body=b""),
    res: @crescent.HttpResponse(status_code=OK),
    params: {},
  }
}

///|
test "origin=* with credentials=true reflects request origin" {
  let event = make_event(Get, { "origin": "https://myapp.com" })
  @cors.append_cors_headers(event, origin="*", credentials=true)
  guard event.res.headers
    is {
      "Access-Control-Allow-Origin": "https://myapp.com",
      "Access-Control-Allow-Credentials": "true",
      "Vary": "Origin",
      ..
    } else {
    fail("missing expected CORS response headers")
  }
}

///|
test "explicit origin is preserved with credentials" {
  let event = make_event(Get, { "origin": "https://myapp.com" })
  @cors.append_cors_headers(
    event,
    origin="https://allowed.com",
    credentials=true,
  )
  assert_eq(
    event.res.headers.get("Access-Control-Allow-Origin"),
    Some("https://allowed.com"),
  )
}

///|
test "Vary header handles existing lowercase vary" {
  let event = make_event(Get, { "origin": "https://myapp.com" })
  // Pre-populate a lowercase Vary header with a different token
  event.res.headers["vary"] = "Accept-Encoding"
  @cors.append_cors_headers(event, origin="*", credentials=true)
  // Should append Origin to the existing (lowercase) Vary header,
  // not create a duplicate.
  let mut vary_count = 0
  event.res.headers.each((k, _v) => {
    if k.to_lower() == "vary" {
      vary_count = vary_count + 1
    }
  })
  assert_eq(vary_count, 1)
  // The existing header should now contain both tokens
  let vary = event.res.headers.get("vary").unwrap()
  assert_true(vary.contains("Accept-Encoding"))
  assert_true(vary.contains("Origin"))
}

///|
test "Vary header doesn't duplicate Origin token" {
  let event = make_event(Get, { "origin": "https://myapp.com" })
  event.res.headers["Vary"] = "Origin"
  @cors.append_cors_headers(event, origin="*", credentials=true)
  // Should not create "Origin, Origin"
  assert_eq(event.res.headers.get("Vary"), Some("Origin"))
}

///|
test "origin=* without credentials stays as *" {
  let event = make_event(Get, { "origin": "https://any.com" })
  @cors.append_cors_headers(event, origin="*", credentials=false)
  assert_eq(event.res.headers.get("Access-Control-Allow-Origin"), Some("*"))
}

///|
test "is_preflight_request requires cors headers and options" {
  debug_inspect(
    @cors.is_preflight_request(
      make_event(Options, {
        "origin": "https://example.com",
        "access-control-request-method": "PUT",
      }),
    ),
    content="true",
  )
  debug_inspect(
    @cors.is_preflight_request(
      make_event(Options, { "origin": "https://example.com" }),
    ),
    content="false",
  )
  debug_inspect(
    @cors.is_preflight_request(
      make_event(Get, {
        "origin": "https://example.com",
        "access-control-request-method": "PUT",
      }),
    ),
    content="false",
  )
}

///|
suberror ServerNotReady

///|
suberror SocketBindUnavailable

///|
async fn allocate_test_server() -> @http.Server {
  let addr = @socket.Addr::parse("127.0.0.1:0") catch {
    _ => raise SocketBindUnavailable
  }
  @http.Server(addr, reuse_addr=true) catch {
    @os_error.OsError(AccessDenied, ..)
    | @os_error.OsError(_, raw_code=1, ..) => raise SocketBindUnavailable
    err => fail("unexpected bind check failure: \{err}")
  }
}

///|
fn localhost_url(port : Int32, path : String) -> String {
  "http://127.0.0.1:\{port}\{path}"
}

///|
async fn wait_until_ready(port : Int32) -> Unit {
  @async.retry(FixedDelay(20), max_retry=50, () => {
    let (response, _body) = @http.get(localhost_url(port, "/__cors_ready"))
    guard response.code == 200 else { raise ServerNotReady }
  })
}

///|
async fn with_test_server(
  app : @crescent.App,
  run_test : async (Int32) -> Unit,
) -> Unit {
  let server = allocate_test_server()
  let port = server.local_addr().port.to_int()
  app.get("/__cors_ready", _ => "ready")
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => app.serve_on(server))
    wait_until_ready(port)
    run_test(port)
  })
}

///|
async fn issue_request(
  port : Int32,
  meth : @http.RequestMethod,
  path : String,
  headers? : Map[String, String],
) -> (@http.ResponseHeader, Bytes) {
  let client = @http.ClientConnection("http://127.0.0.1:\{port}")
  defer client.close()
  let extra_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  if headers is Some(headers) {
    headers.each((k, v) => extra_headers.set(CaseInsensitiveString(k), v))
  }
  client.request(meth, path, extra_headers~)
  let response = client.end_request()
  let response_body = client.read_all()
  (response, response_body)
}

///|
async fn issue_raw_request_headers(port : Int32, request : String) -> String {
  let addr = @socket.Addr::parse("127.0.0.1:\{port}") catch {
    _ => fail("invalid raw request address")
  }
  let client = @socket.Tcp::connect(addr)
  defer client.close()
  client.write(@utf8.encode(request))
  match client.read_until(b"\r\n\r\n") {
    Some(bytes) => @utf8.decode(bytes) catch { _ => "" }
    None => ""
  }
}

///|
async test "handle_cors serves preflight requests through async server" {
  let handler_called = Ref(false)
  let app = @crescent.App()
  app.use_middleware(
    @cors.handle_cors(
      origin="https://frontend.example",
      methods="GET, PATCH",
      allow_headers="Content-Type, Authorization",
      credentials=true,
      max_age=7200,
    ),
  )
  app.options("/resource", _ => {
    handler_called.val = true
    @crescent.text("unexpected")
  })
  with_test_server(app, port => {
    let (response, body) = issue_request(port, Options, "/resource", headers={
      "origin": "https://frontend.example",
      "access-control-request-method": "PATCH",
    })
    assert_eq(response.code, 200)
    assert_eq(body, b"")
    assert_eq(
      response.headers.get("access-control-allow-origin"),
      Some("https://frontend.example"),
    )
    assert_eq(
      response.headers.get("access-control-allow-methods"),
      Some("GET, PATCH"),
    )
    assert_eq(
      response.headers.get("access-control-allow-headers"),
      Some("Content-Type, Authorization"),
    )
    assert_eq(
      response.headers.get("access-control-allow-credentials"),
      Some("true"),
    )
    assert_eq(response.headers.get("access-control-max-age"), Some("7200"))
    debug_inspect(handler_called.val, content="false")
  })
}

///|
async test "handle_cors decorates normal requests through async server" {
  let app = @crescent.App()
  app.use_middleware(
    @cors.handle_cors(
      origin="https://frontend.example",
      methods="GET, POST",
      allow_headers="Content-Type",
      expose_headers="X-Trace-Id",
      credentials=true,
    ),
  )
  app.get("/resource", _ => "ok")
  with_test_server(app, port => {
    let (response, body) = issue_request(port, Get, "/resource", headers={
      "origin": "https://frontend.example",
    })
    assert_eq(response.code, 200)
    assert_eq(@utf8.decode(body) catch { _ => "" }, "ok")
    assert_eq(
      response.headers.get("access-control-allow-origin"),
      Some("https://frontend.example"),
    )
    assert_eq(
      response.headers.get("access-control-allow-methods"),
      Some("GET, POST"),
    )
    assert_eq(
      response.headers.get("access-control-allow-headers"),
      Some("Content-Type"),
    )
    assert_eq(
      response.headers.get("access-control-expose-headers"),
      Some("X-Trace-Id"),
    )
    assert_eq(
      response.headers.get("access-control-allow-credentials"),
      Some("true"),
    )
  })
}

///|
async test "handle_cors does not short-circuit non-preflight options" {
  let handler_called = Ref(false)
  let app = @crescent.App()
  app.use_middleware(
    @cors.handle_cors(
      origin="https://frontend.example",
      methods="GET, OPTIONS",
      allow_headers="Content-Type",
      expose_headers="X-Trace-Id",
      credentials=true,
    ),
  )
  app.options("/resource", _ => {
    handler_called.val = true
    @crescent.text("regular-options")
  })
  with_test_server(app, port => {
    let (response, body) = issue_request(port, Options, "/resource", headers={
      "origin": "https://frontend.example",
    })
    assert_eq(response.code, 200)
    assert_eq(@utf8.decode(body) catch { _ => "" }, "regular-options")
    assert_eq(
      response.headers.get("access-control-allow-origin"),
      Some("https://frontend.example"),
    )
    assert_eq(
      response.headers.get("access-control-allow-methods"),
      Some("GET, OPTIONS"),
    )
    assert_eq(
      response.headers.get("access-control-allow-headers"),
      Some("Content-Type"),
    )
    assert_eq(
      response.headers.get("access-control-expose-headers"),
      Some("X-Trace-Id"),
    )
    assert_eq(
      response.headers.get("access-control-allow-credentials"),
      Some("true"),
    )
    // non-preflight OPTIONS must NOT carry a preflight-only Max-Age
    assert_eq(response.headers.get("access-control-max-age"), None)
    debug_inspect(handler_called.val, content="true")
  })
}

///|
async test "handle_cors accepts mixed-case preflight headers" {
  let app = @crescent.App()
  app.use_middleware(
    @cors.handle_cors(
      origin="https://frontend.example",
      methods="GET, PATCH",
      allow_headers="Content-Type, Authorization",
      credentials=true,
      max_age=7200,
    ),
  )
  app.options("/resource", _ => @crescent.text("unexpected"))
  with_test_server(app, port => {
    let response_headers = issue_raw_request_headers(
      port, "OPTIONS /resource HTTP/1.1\r\nHost: localhost\r\nOrIgIn: https://frontend.example\r\nAcCeSs-CoNtRoL-ReQuEsT-MeThOd: PATCH\r\nConnection: close\r\n\r\n",
    )
    assert_true(response_headers.has_prefix("HTTP/1.1 200 "))
    assert_true(
      response_headers.contains(
        "Access-Control-Allow-Origin: https://frontend.example",
      ),
    )
    assert_true(
      response_headers.contains("Access-Control-Allow-Methods: GET, PATCH"),
    )
    assert_true(
      response_headers.contains(
        "Access-Control-Allow-Headers: Content-Type, Authorization",
      ),
    )
    assert_true(
      response_headers.contains("Access-Control-Allow-Credentials: true"),
    )
    assert_true(response_headers.contains("Access-Control-Max-Age: 7200"))
  })
}
