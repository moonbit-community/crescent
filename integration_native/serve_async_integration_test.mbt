///|
struct TestStaticProvider {}

///|
struct EncodedStaticProvider {}

///|
suberror ServerNotReady

///|
suberror SocketBindUnavailable

///|
async fn allocate_test_server() -> @http.Server {
  let addr = @socket.Addr::parse("127.0.0.1:0") catch {
    _ => raise SocketBindUnavailable
  }
  Server(addr, reuse_addr=true) catch {
    @os_error.OsError(AccessDenied, ..)
    | @os_error.OsError(_, raw_code=1, ..) => raise SocketBindUnavailable
    err => fail("unexpected bind check failure: \{err}")
  }
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_meta(
  _,
  id,
) {
  match id {
    "" => Some(StaticAssetMeta(asset_type="text/html; charset=utf-8", size=5L))
    "hello.txt" =>
      Some(StaticAssetMeta(asset_type="text/plain; charset=utf-8", size=2L))
    _ => None
  }
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_contents(
  _,
  id,
) {
  match id {
    "" => @crescent.html("index")
    "hello.txt" => @crescent.text("hi")
    _ => @crescent.HttpResponse(status_code=NotFound).body("Not Found")
  }
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_type(
  _,
  _ext,
) -> String? {
  None
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_encodings(
  _,
) -> Map[String, String] {
  {}
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_index_names(
  _,
) -> Array[String] {
  ["index.html"]
}

///|
impl @crescent.ServeStaticProvider for TestStaticProvider with fn get_fallthrough(
  _,
) -> Bool {
  false
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_meta(
  _,
  id,
) {
  match id {
    "hello.txt.gz" =>
      Some(
        StaticAssetMeta(
          asset_type="text/plain; charset=utf-8",
          etag="\"encoded-v1\"",
          mtime=1_709_251_199L,
          encoding="gzip",
          size=7L,
        ),
      )
    _ => None
  }
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_contents(
  _,
  id,
) {
  match id {
    "hello.txt.gz" => @crescent.HttpResponse(status_code=OK).body(b"encoded")
    _ => @crescent.HttpResponse(status_code=NotFound).body("Not Found")
  }
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_type(
  _,
  _ext,
) -> String? {
  None
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_encodings(
  _,
) -> Map[String, String] {
  { "gzip": ".gz" }
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_index_names(
  _,
) -> Array[String] {
  ["index.html"]
}

///|
impl @crescent.ServeStaticProvider for EncodedStaticProvider with fn get_fallthrough(
  _,
) -> Bool {
  false
}

///|
fn localhost_url(port : Int32, path : String) -> String {
  "http://127.0.0.1:\{port}\{path}"
}

///|
async fn wait_until_ready(port : Int32) -> Unit {
  @async.retry(FixedDelay(20), max_retry=50, () => {
    let (response, _body) = @http.get(localhost_url(port, "/__app_ready"))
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
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => app.serve_on(server))
    wait_until_ready(port)
    run_test(port)
  })
}

///|
async fn with_test_server_options(
  app : @crescent.App,
  options~ : @crescent.NativeServeOptions,
  run_test : async (Int32) -> Unit,
) -> Unit {
  let server = allocate_test_server()
  let port = server.local_addr().port.to_int()
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => app.serve_on(server, options~))
    wait_until_ready(port)
    run_test(port)
  })
}

///|
async fn with_port_bound_test_server(
  app : @crescent.App,
  run_test : async (Int32) -> Unit,
) -> Unit {
  app.get("/__app_ready", _ => "ready")
  let start_offset = @async.now().to_int() % 20_000
  for attempt = 0; attempt < 2_048; attempt = attempt + 1 {
    let port = 40_000 + (start_offset + attempt) % 20_000
    let mut started = false
    @async.with_task_group(group => {
      let task = group.spawn(no_wait=true, allow_failure=true, () => {
        app.serve(port~)
      })
      try @async.with_timeout_opt(50, () => task.wait()) catch {
        @os_error.OsError(AccessDenied, ..)
        | @os_error.OsError(_, raw_code=1, ..) => raise SocketBindUnavailable
        @os_error.OsError(_, raw_code=48 | 98 | 10048, ..) => ()
        err => raise err
      } noraise {
        Some(_) => raise ServerNotReady
        None => {
          wait_until_ready(port)
          run_test(port)
          task.cancel()
          ignore(task.wait()) catch {
            _ => ()
          }
          started = true
        }
      }
    })
    if started {
      return
    }
  }
  raise SocketBindUnavailable
}

///|
async fn with_two_test_servers(
  app1 : @crescent.App,
  app2 : @crescent.App,
  run_test : async (Int32, Int32) -> Unit,
) -> Unit {
  let server1 = allocate_test_server()
  let server2 = allocate_test_server()
  let port1 = server1.local_addr().port.to_int()
  let port2 = server2.local_addr().port.to_int()
  app1.get("/__app_ready", _ => "ready")
  app2.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => app1.serve_on(server1))
    group.spawn_bg(no_wait=true, () => app2.serve_on(server2))
    wait_until_ready(port1)
    wait_until_ready(port2)
    run_test(port1, port2)
  })
}

///|
async fn issue_request(
  port : Int32,
  meth : @http.RequestMethod,
  path : String,
  body? : Bytes,
  headers? : Map[String, String],
) -> (@http.ResponseHeader, Bytes) {
  let client = @http.ClientConnection("http://127.0.0.1:\{port}")
  defer client.close()
  let extra_headers : Map[@http.CaseInsensitiveString, String] = Map([])
  if headers is Some(headers) {
    headers.each((k, v) => extra_headers.set(CaseInsensitiveString(k), v))
  }
  client.request(meth, path, extra_headers~)
  match body {
    Some(body) => client.write(body)
    None => ()
  }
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
async fn issue_raw_request_response(
  port : Int32,
  request : String,
) -> (String, String) {
  let addr = @socket.Addr::parse("127.0.0.1:\{port}") catch {
    _ => fail("invalid raw request address")
  }
  let client = @socket.Tcp::connect(addr)
  defer client.close()
  client.write(@utf8.encode(request))
  read_raw_http_response(client)
}

///|
async fn read_raw_http_response(client : @socket.Tcp) -> (String, String) {
  let headers = match client.read_until(b"\r\n\r\n") {
    Some(bytes) => @utf8.decode(bytes) catch { _ => "" }
    None => ""
  }
  let body = if raw_header_value(headers, "Transfer-Encoding")
    .unwrap_or("")
    .to_lower()
    .contains("chunked") {
    read_chunked_http_body(client)
  } else {
    match raw_header_value(headers, "Content-Length") {
      Some(length_text) => {
        let length = @string.parse_int(length_text) catch { _ => 0 }
        if length == 0 {
          ""
        } else {
          @utf8.decode(client.read_exactly(length)) catch {
            _ => ""
          }
        }
      }
      None => @utf8.decode(client.read_all()) catch { _ => "" }
    }
  }
  (headers, body)
}

///|
fn repeated_ascii_text(piece : String, count : Int32) -> String {
  let buffer = Buffer()
  for _ in 0..<count {
    buffer.write_string_utf8(piece)
  }
  @utf8.decode(buffer.contents()) catch {
    _ => ""
  }
}

///|
async fn read_chunked_http_body(client : @socket.Tcp) -> String {
  let buffer = Buffer()
  for ;; {
    let chunk_len_line = match client.read_until(b"\r\n") {
      Some(bytes) => @utf8.decode(bytes) catch { _ => "" }
      None => ""
    }
    guard chunk_len_line != "" else {
      fail("unexpected EOF while reading chunked response size")
    }
    let chunk_len_text = match chunk_len_line.find(";") {
      Some(index) => chunk_len_line[:index].to_owned()
      None => chunk_len_line
    }
    let chunk_len = @string.parse_int(
      chunk_len_text.trim(chars="\r\n"),
      radix=16,
    ) catch {
      _ => fail("invalid chunked response size: \{chunk_len_text}")
    }
    if chunk_len == 0 {
      guard client.read_exactly(2) == b"\r\n" else {
        fail("invalid chunked response terminator")
      }
      return @utf8.decode(buffer.contents()) catch {
        _ => fail("chunked response body is not valid UTF-8")
      }
    }
    buffer.write_bytesview(client.read_exactly(chunk_len))
    guard client.read_exactly(2) == b"\r\n" else {
      fail("invalid chunked response chunk terminator")
    }
  }
}

///|
fn websocket_close_code_from_wire(code : UInt32) -> @websocket.CloseCode {
  match code {
    1000 => Normal
    1001 => GoingAway
    1002 => ProtocolError
    1003 => UnsupportedData
    1006 => Abnormal
    1007 => InvalidFramePayload
    1008 => PolicyViolation
    1009 => MessageTooBig
    1010 => MissingExtension
    1011 => InternalError
    _ => Other(code.to_uint16())
  }
}

///|
async fn read_raw_websocket_close_frame(
  client : @http.ClientConnection,
) -> (@websocket.CloseCode, String?) {
  let (opcode, payload) = read_raw_websocket_frame(client)
  assert_eq(opcode, 0x08)
  if payload is [u16be(code), .. reason] {
    let reason = @utf8.decode(reason) catch {
      _ => fail("websocket close reason was not valid UTF-8")
    }
    let reason = if reason == "" { None } else { Some(reason) }
    (websocket_close_code_from_wire(code), reason)
  } else {
    (Normal, None)
  }
}

///|
async fn read_raw_websocket_frame_opt(
  client : @http.ClientConnection,
  timeout_ms : Int32,
) -> (Int32, Bytes)? {
  let header = match
    @async.with_timeout_opt(timeout_ms, () => client.read_exactly(2)) {
    Some(header) => header
    None => return None
  }
  let opcode = header[0].to_int() & 0x0f
  let payload_len = header[1].to_int() & 0x7f
  guard payload_len < 126 else {
    fail("unexpected extended websocket frame length: \{payload_len}")
  }
  let payload = if payload_len == 0 {
    b""
  } else {
    match
      @async.with_timeout_opt(timeout_ms, () => client.read_exactly(payload_len)) {
      Some(payload) => payload
      None => fail("timed out waiting for websocket frame payload")
    }
  }
  Some((opcode, payload))
}

///|
async fn read_raw_websocket_frame(
  client : @http.ClientConnection,
) -> (Int32, Bytes) {
  match read_raw_websocket_frame_opt(client, 200) {
    Some(frame) => frame
    None => fail("timed out waiting for websocket frame header")
  }
}

///|
async fn issue_raw_websocket_close(
  port : Int32,
  path : String,
  frames : Array[Bytes],
) -> (@websocket.CloseCode, String?) {
  let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
  defer http_client.close()
  ignore(@websocket.from_http_client(http_client, path))
  for frame in frames {
    http_client.write(frame)
    http_client.flush_partial_data()
  }
  read_raw_websocket_close_frame(http_client)
}

///|
fn uint16_be_bytes(value : UInt16) -> Bytes {
  let result = FixedArray::make(2, b'\x00')
  result.unsafe_write_uint16_be(0, value)
  result.unsafe_reinterpret_as_bytes()
}

///|
fn raw_websocket_close_frame(code : UInt16, reason : Bytes) -> Bytes {
  let payload_len = 2 + reason.length()
  Bytes::from_array(
    [
      b'\x88',
      (0x80 | payload_len).to_byte(),
      b'\x00',
      b'\x00',
      b'\x00',
      b'\x00',
      ..uint16_be_bytes(code).to_array(),
      ..reason.to_array(),
    ],
  )
}

///|
fn raw_websocket_small_frame(first_byte : Byte, payload : Bytes) -> Bytes {
  Bytes::from_array(
    [
      first_byte,
      (0x80 | payload.length()).to_byte(),
      b'\x00',
      b'\x00',
      b'\x00',
      b'\x00',
      ..payload.to_array(),
    ],
  )
}

///|
fn raw_header_value(raw_headers : String, header_name : String) -> String? {
  let needle = header_name.to_lower()
  for line in raw_headers.split("\r\n") {
    match line.find(":") {
      Some(index) => {
        let key = line[:index].to_owned().to_lower()
        if key == needle {
          return Some(line[index + 1:].trim(chars=" ").to_owned())
        }
      }
      None => ()
    }
  }
  None
}

///|
fn raw_header_count(raw_headers : String, header_name : String) -> Int32 {
  let needle = header_name.to_lower()
  let mut count = 0
  for line in raw_headers.split("\r\n") {
    match line.find(":") {
      Some(index) => {
        let key = line[:index].to_owned().to_lower()
        if key == needle {
          count += 1
        }
      }
      None => ()
    }
  }
  count
}

///|
async test "serve strips query and reads put bodies" {
  let app = @crescent.App()
  app.get("/hello/:name", event => {
    let name = event.params.get("name").unwrap_or("world")
    event.res.headers.set("X-Raw-Url", event.req.url)
    event.res.headers.set("X-Path", event.req.path())
    event.res.headers.set("X-Lang", event.req.get_query("lang").unwrap_or(""))
    "Hello, \{name}!"
  })
  app.put("/echo/:name", event => {
    let name = event.params.get("name").unwrap_or("")
    let payload : String = event.req.body() catch { _ => "" }
    event.res.headers.set("X-Kind", event.req.get_query("kind").unwrap_or(""))
    @crescent.HttpResponse(status_code=OK).body("\{name}:\{payload}")
  })
  with_test_server(app, port => {
    let (response1, body1) = @http.get(
      localhost_url(port, "/hello/moonbit?lang=en"),
    )
    assert_eq(response1.code, 200)
    inspect(body1.text(), content="Hello, moonbit!")
    inspect(
      response1.headers.get("x-raw-url").unwrap_or(""),
      content="/hello/moonbit?lang=en",
    )
    inspect(
      response1.headers.get("x-path").unwrap_or(""),
      content="/hello/moonbit",
    )
    inspect(response1.headers.get("x-lang").unwrap_or(""), content="en")

    let (response2, body2) = @http.put_text(
      localhost_url(port, "/echo/native?kind=test"),
      "payload",
    )
    assert_eq(response2.code, 200)
    inspect(body2.text(), content="native:payload")
    inspect(response2.headers.get("x-kind").unwrap_or(""), content="test")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve preserves middleware onion order" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.use_middleware((event, next) => {
    if event.req.url != "/__app_ready" {
      log.push("before-1")
    }
    let responder = next()
    if event.req.url != "/__app_ready" {
      log.push("after-1")
    }
    responder
  })
  app.use_middleware((event, next) => {
    if event.req.url != "/__app_ready" {
      log.push("before-2")
    }
    let responder = next()
    if event.req.url != "/__app_ready" {
      log.push("after-2")
    }
    responder
  })
  app.get("/", _ => {
    log.push("handler")
    "ok"
  })
  with_test_server(app, port => {
    let (response, body) = @http.get(localhost_url(port, "/"))
    assert_eq(response.code, 200)
    inspect(body.text(), content="ok")
    inspect(log.join(","), content="before-1,before-2,handler,after-2,after-1")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps invalid websocket opcodes connection-local and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
    defer http_client.close()
    let ws_client = @websocket.from_http_client(http_client, "/ws")
    defer ws_client.close()
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        http_client.write(Bytes::from_array([b'\x8b', b'\x00']))
      })
      try
        @async.with_timeout_opt(200, () => ws_client.recv().read_all())
      catch {
        @websocket.ConnectionClosed(ProtocolError, Some(reason)) =>
          inspect(reason, content="Invalid OP code 11")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected invalid websocket opcode close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail("expected invalid websocket opcode close, got error: \{err}")
      } noraise {
        Some(bytes) =>
          fail(
            "expected invalid websocket opcode close, got \{bytes.length()} bytes",
          )
        None => fail("timed out waiting for invalid websocket opcode close")
      }
    })
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps invalid websocket text payloads connection-local and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()
    client
    ..start_message(Text)
    ..write(Bytes::from_array([b'\x80']))
    .end_message()
    try @async.with_timeout_opt(200, () => client.recv().read_all()) catch {
      @websocket.ConnectionClosed(InvalidFramePayload, Some(reason)) =>
        inspect(reason, content="Text message is not valid UTF8")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected invalid websocket text payload close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail("expected invalid websocket text payload close, got error: \{err}")
    } noraise {
      Some(bytes) =>
        fail(
          "expected invalid websocket text payload close, got \{bytes.length()} bytes",
        )
      None => fail("timed out waiting for invalid websocket text payload close")
    }
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps websocket protocol edge failures connection-local and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    async fn expect_bad_ws_frame(
      frame : Bytes,
      expected_code : @websocket.CloseCode,
      expected_reason : String,
    ) -> Unit {
      let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
      defer http_client.close()
      let ws_client = @websocket.from_http_client(http_client, "/ws")
      defer ws_client.close()
      @async.with_task_group(group => {
        group.spawn_bg(() => http_client.write(frame))
        try
          @async.with_timeout_opt(200, () => ws_client.recv().read_all())
        catch {
          @websocket.ConnectionClosed(code, Some(reason)) => {
            assert_eq(code, expected_code)
            inspect(reason, content=expected_reason)
          }
          @websocket.ConnectionClosed(code, reason) =>
            fail(
              "expected \{@debug.to_string(expected_code)} / \{expected_reason}, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          err => fail("expected websocket protocol close, got error: \{err}")
        } noraise {
          Some(bytes) =>
            fail(
              "expected websocket protocol close, got \{bytes.length()} bytes",
            )
          None => fail("timed out waiting for websocket protocol close")
        }
      })
    }

    expect_bad_ws_frame(
      Bytes::from_array([b'\xc1', b'\x00']),
      MissingExtension,
      "Reserved bits are not zero",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    expect_bad_ws_frame(
      Bytes::from_array([b'\x09', b'\x00']),
      ProtocolError,
      "Control frames must not be fragmented",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 3 && closed.val == 3 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps websocket sequencing and control-size failures connection-local and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let too_long_control_len : UInt16 = 128
    fn u16_to_bytes(len : UInt16) -> Bytes {
      let result = FixedArray::make(2, b'\x00')
      result.unsafe_write_uint16_be(0, len)
      result.unsafe_reinterpret_as_bytes()
    }

    async fn expect_bad_ws_frames(
      frames : Array[Bytes],
      expected_code : @websocket.CloseCode,
      expected_reason : String,
    ) -> Unit {
      let (code, reason) = issue_raw_websocket_close(port, "/ws", frames)
      assert_eq(code, expected_code)
      inspect(reason.unwrap_or(""), content=expected_reason)
    }

    expect_bad_ws_frames(
      [
        Bytes::from_array([b'\x01', b'\x80', b'\x00', b'\x00', b'\x00', b'\x00']),
        Bytes::from_array([b'\x81', b'\x80', b'\x00', b'\x00', b'\x00', b'\x00']),
      ],
      ProtocolError,
      "New message within a fragmented message",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    expect_bad_ws_frames(
      [
        Bytes::from_array(
          [
            b'\x89',
            b'\xfe',
            ..u16_to_bytes(too_long_control_len).to_array(),
            b'\x00',
            b'\x00',
            b'\x00',
            b'\x00',
          ],
        ),
      ],
      MessageTooBig,
      "Control frame too long",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 3 && closed.val == 3 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps websocket continuation and length-format failures connection-local and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    async fn expect_bad_ws_frames(
      frames : Array[Bytes],
      expected_code : @websocket.CloseCode,
      expected_reason : String,
    ) -> Unit {
      let (code, reason) = issue_raw_websocket_close(port, "/ws", frames)
      assert_eq(code, expected_code)
      inspect(reason.unwrap_or(""), content=expected_reason)
    }

    expect_bad_ws_frames(
      [
        Bytes::from_array([b'\x80', b'\x80', b'\x00', b'\x00', b'\x00', b'\x00']),
      ],
      ProtocolError,
      "Unexpected continuation frame",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    expect_bad_ws_frames(
      [
        Bytes::from_array([
          b'\x81', b'\xfe', b'\x00', b'\x7d', b'\x00', b'\x00', b'\x00', b'\x00',
        ]),
      ],
      ProtocolError,
      "Invalid payload length format",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })

    expect_bad_ws_frames(
      [
        Bytes::from_array([
          b'\x81', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff', b'\xff',
          b'\xff', b'\xff', b'\x00', b'\x00', b'\x00', b'\x00',
        ]),
      ],
      ProtocolError,
      "Invalid payload length format",
    )
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 3 && closed.val == 3 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 4 && closed.val == 4 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve echoes websocket close reasons and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let (code, reason) = issue_raw_websocket_close(port, "/ws", [
      raw_websocket_close_frame(1000, b"bye"),
    ])
    assert_eq(code, Normal)
    inspect(reason.unwrap_or(""), content="bye")
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve rejects invalid websocket close reasons and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let (code, reason) = issue_raw_websocket_close(port, "/ws", [
      raw_websocket_close_frame(1000, Bytes::from_array([b'\x80'])),
    ])
    assert_eq(code, InvalidFramePayload)
    inspect(reason.unwrap_or(""), content="Invalid UTF8 in close reason")
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve auto-replies to websocket ping frames without leaking control messages" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
    defer http_client.close()
    let ws_client = @websocket.from_http_client(http_client, "/ws")
    defer ws_client.close()

    let ping_payload = b"pong"
    http_client.write(
      Bytes::from_array(
        [
          b'\x89',
          b'\x84',
          b'\x00',
          b'\x00',
          b'\x00',
          b'\x00',
          ..ping_payload.to_array(),
        ],
      ),
    )
    let (opcode, payload) = read_raw_websocket_frame(http_client)
    assert_eq(opcode, 0x0a)
    inspect(
      @utf8.decode(payload) catch {
        _ => fail("websocket pong payload was not valid UTF-8")
      },
      content="pong",
    )
    assert_eq(messages.val, 0)

    ws_client.send_text("ok")
    inspect(ws_client.recv().text.read_all(), content="ok")
    ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve ignores unsolicited websocket pong frames without leaking control messages" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
    defer http_client.close()
    let ws_client = @websocket.from_http_client(http_client, "/ws")
    defer ws_client.close()

    http_client.write(
      Bytes::from_array(
        [
          b'\x8a',
          b'\x84',
          b'\x00',
          b'\x00',
          b'\x00',
          b'\x00',
          ..b"noop".to_array(),
        ],
      ),
    )
    match read_raw_websocket_frame_opt(http_client, 100) {
      None => ()
      Some((opcode, payload)) =>
        fail(
          "expected no wire response to unsolicited pong, got opcode \{opcode} with \{payload.length()} bytes",
        )
    }
    assert_eq(messages.val, 0)

    ws_client.send_text("ok")
    inspect(ws_client.recv().text.read_all(), content="ok")
    ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve routes fragmented websocket messages while replying to in-flight pings" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
    defer http_client.close()
    ignore(@websocket.from_http_client(http_client, "/ws"))

    http_client.write(raw_websocket_small_frame(b'\x01', b"a"))
    http_client.write(raw_websocket_small_frame(b'\x89', b"mid!"))
    http_client.write(raw_websocket_small_frame(b'\x80', b"b"))

    let (pong_opcode, pong_payload) = read_raw_websocket_frame(http_client)
    assert_eq(pong_opcode, 0x0a)
    inspect(
      @utf8.decode(pong_payload) catch {
        _ => fail("websocket pong payload was not valid UTF-8")
      },
      content="mid!",
    )

    let (text_opcode, text_payload) = read_raw_websocket_frame(http_client)
    assert_eq(text_opcode, 0x01)
    inspect(
      @utf8.decode(text_payload) catch {
        _ => fail("websocket text payload was not valid UTF-8")
      },
      content="ab",
    )
    assert_eq(messages.val, 1)

    http_client.write(raw_websocket_close_frame(1000, b""))
    let (close_code, close_reason) = read_raw_websocket_close_frame(http_client)
    assert_eq(close_code, Normal)
    inspect(close_reason.unwrap_or(""), content="")
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("ok")
    inspect(healthy_ws_client.recv().text.read_all(), content="ok")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 2)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve replies to multiple websocket pings in order without leaking control messages" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let messages : Ref[Int32] = Ref(0)
  let healthy_hits : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => {
        messages.val += 1
        peer.text(text)
      }
      Message(peer, Binary(bytes)) => {
        messages.val += 1
        peer.binary(bytes)
      }
      Close(_) => closed.val += 1
    }
  })
  app.get("/healthy", _ => {
    healthy_hits.val += 1
    "ok"
  })
  with_test_server(app, port => {
    let http_client = @http.ClientConnection("http://127.0.0.1:\{port}")
    defer http_client.close()
    ignore(@websocket.from_http_client(http_client, "/ws"))

    http_client.write(raw_websocket_small_frame(b'\x89', b"p1"))
    http_client.write(raw_websocket_small_frame(b'\x89', b"p2"))

    let (first_opcode, first_payload) = read_raw_websocket_frame(http_client)
    assert_eq(first_opcode, 0x0a)
    inspect(
      @utf8.decode(first_payload) catch {
        _ => fail("first websocket pong payload was not valid UTF-8")
      },
      content="p1",
    )

    let (second_opcode, second_payload) = read_raw_websocket_frame(http_client)
    assert_eq(second_opcode, 0x0a)
    inspect(
      @utf8.decode(second_payload) catch {
        _ => fail("second websocket pong payload was not valid UTF-8")
      },
      content="p2",
    )
    assert_eq(messages.val, 0)

    http_client.write(raw_websocket_small_frame(b'\x81', b"ok"))
    let (text_opcode, text_payload) = read_raw_websocket_frame(http_client)
    assert_eq(text_opcode, 0x01)
    inspect(
      @utf8.decode(text_payload) catch {
        _ => fail("websocket text payload was not valid UTF-8")
      },
      content="ok",
    )

    http_client.write(raw_websocket_close_frame(1000, b""))
    let (close_code, close_reason) = read_raw_websocket_close_frame(http_client)
    assert_eq(close_code, Normal)
    inspect(close_reason.unwrap_or(""), content="")
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 1)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
    assert_eq(healthy_hits.val, 1)

    let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer healthy_ws_client.close()
    healthy_ws_client.send_text("fresh")
    inspect(healthy_ws_client.recv().text.read_all(), content="fresh")
    healthy_ws_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 2 && closed.val == 2 else { raise ServerNotReady }
    })
    assert_eq(messages.val, 2)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on enforces max_connections" {
  let app = @crescent.App()
  let gate = @async.Queue(kind=Unbounded)
  let started : Ref[Int32] = Ref(0)
  app.get("/serial", _ => {
    started.val += 1
    ignore(gate.get())
    "ok"
  })
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(server, options=NativeServeOptions(max_connections=1))
    })
    wait_until_ready(port)

    let first = group.spawn(no_wait=true, () => {
      @http.get(localhost_url(port, "/serial"))
    })
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard started.val == 1 else { raise ServerNotReady }
    })

    let second = group.spawn(no_wait=true, () => {
      @http.get(localhost_url(port, "/serial"))
    })
    match @async.with_timeout_opt(100, () => second.wait()) {
      None => ()
      Some(_) =>
        fail(
          "expected second request to remain blocked while max_connections=1",
        )
    }
    assert_eq(started.val, 1)

    gate.put(())
    let (first_response, first_body) = first.wait()
    assert_eq(first_response.code, 200)
    inspect(first_body.text(), content="ok")

    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard started.val == 2 else { raise ServerNotReady }
    })
    match @async.with_timeout_opt(100, () => second.wait()) {
      None => ()
      Some(_) =>
        fail(
          "expected second request to stay blocked until the first handler releases it",
        )
    }

    gate.put(())
    let (second_response, second_body) = second.wait()
    assert_eq(second_response.code, 200)
    inspect(second_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on rejects non-positive max_connections" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(server, options=NativeServeOptions(max_connections=0))
  catch {
    @crescent.NativeServeError::InvalidMaxConnections(0) => ()
    err => fail("unexpected invalid max_connections error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject max_connections=0")
  }
}

///|
async test "serve rejects non-positive max_connections" {
  let app = @crescent.App()
  try app.serve(port=0, options=NativeServeOptions(max_connections=0)) catch {
    @crescent.NativeServeError::InvalidMaxConnections(0) => ()
    err => fail("unexpected invalid max_connections error: \{err}")
  } noraise {
    _ => fail("expected serve to reject max_connections=0")
  }
}

///|
async test "serve_on enforces max_request_body_bytes for fixed-length bodies" {
  let app = @crescent.App()
  let handled : Ref[Int32] = Ref(0)
  app.post("/body", event => {
    handled.val += 1
    event.req.raw_body
  })
  app.get("/healthy", _ => "ok")
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(server, options=NativeServeOptions(max_request_body_bytes=4))
    })
    wait_until_ready(port)

    let (ok_response, ok_body) = @http.post_text(
      localhost_url(port, "/body"),
      "moon",
      headers={ "Connection": "close" },
    )
    assert_eq(ok_response.code, 200)
    inspect(ok_body.text(), content="moon")
    assert_eq(handled.val, 1)

    let (rejected_response, rejected_body) = @http.post_text(
      localhost_url(port, "/body"),
      "moonbit",
      headers={ "Connection": "close" },
    )
    assert_eq(rejected_response.code, 413)
    assert_eq(rejected_response.headers.get("connection"), Some("close"))
    inspect(
      rejected_body.text().trim(chars="\r\n"),
      content="Request Entity Too Large",
    )
    assert_eq(handled.val, 1)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on treats max_request_body_bytes=0 as empty-body only" {
  let app = @crescent.App()
  let handled : Ref[Int32] = Ref(0)
  app.post("/body", event => {
    handled.val += 1
    event.req.raw_body.length().to_string()
  })
  app.get("/healthy", _ => "ok")
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(server, options=NativeServeOptions(max_request_body_bytes=0))
    })
    wait_until_ready(port)

    let (empty_response, empty_body) = @http.post_text(
      localhost_url(port, "/body"),
      "",
      headers={ "Connection": "close" },
    )
    assert_eq(empty_response.code, 200)
    inspect(empty_body.text(), content="0")
    assert_eq(handled.val, 1)

    let (empty_chunked_headers, empty_chunked_body) = issue_raw_request_response(
      port, "POST /body HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n",
    )
    inspect(
      empty_chunked_headers.has_prefix("HTTP/1.1 200 OK").to_string(),
      content="true",
    )
    inspect(empty_chunked_body.trim(chars="\r\n"), content="0")
    assert_eq(handled.val, 2)

    let (fixed_response, fixed_body) = @http.post_text(
      localhost_url(port, "/body"),
      "x",
      headers={ "Connection": "close" },
    )
    assert_eq(fixed_response.code, 413)
    inspect(
      fixed_body.text().trim(chars="\r\n"),
      content="Request Entity Too Large",
    )
    assert_eq(handled.val, 2)

    let (chunked_headers, chunked_body) = issue_raw_request_response(
      port, "POST /body HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n1\r\nx\r\n0\r\n\r\n",
    )
    inspect(
      chunked_headers
      .has_prefix("HTTP/1.1 413 RequestEntityTooLarge")
      .to_string(),
      content="true",
    )
    inspect(chunked_body.trim(chars="\r\n"), content="Request Entity Too Large")
    assert_eq(handled.val, 2)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on enforces max_request_body_bytes for chunked bodies" {
  let app = @crescent.App()
  let handled : Ref[Int32] = Ref(0)
  app.post("/body", event => {
    handled.val += 1
    event.req.raw_body
  })
  app.get("/healthy", _ => "ok")
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(server, options=NativeServeOptions(max_request_body_bytes=4))
    })
    wait_until_ready(port)

    let (headers, body) = issue_raw_request_response(
      port, "POST /body HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n3\r\nmoo\r\n4\r\nnbit\r\n0\r\n\r\n",
    )
    inspect(
      headers.has_prefix("HTTP/1.1 413 RequestEntityTooLarge").to_string(),
      content="true",
    )
    inspect(
      raw_header_value(headers, "Connection").unwrap_or(""),
      content="close",
    )
    assert_eq(raw_header_value(headers, "Transfer-Encoding"), None)
    assert_eq(raw_header_value(headers, "Content-Length"), Some("24"))
    inspect(body.trim(chars="\r\n"), content="Request Entity Too Large")
    assert_eq(handled.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on accepts exact-limit chunked bodies across multiple reads" {
  let app = @crescent.App()
  let handled : Ref[Int32] = Ref(0)
  app.post("/body", event => {
    handled.val += 1
    event.req.raw_body.length().to_string()
  })
  app.get("/healthy", _ => "ok")
  app.get("/__app_ready", _ => "ready")
  let chunk1 = repeated_ascii_text("a", 1024)
  let chunk2 = repeated_ascii_text("b", 1024)
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(
        server,
        options=NativeServeOptions(max_request_body_bytes=2048),
      )
    })
    wait_until_ready(port)

    let (headers, body) = issue_raw_request_response(
      port,
      "POST /body HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n400\r\n\{chunk1}\r\n400\r\n\{chunk2}\r\n0\r\n\r\n",
    )
    inspect(headers.has_prefix("HTTP/1.1 200 OK").to_string(), content="true")
    inspect(body.trim(chars="\r\n"), content="2048")
    assert_eq(handled.val, 1)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on rejects negative max_request_body_bytes" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(server, options=NativeServeOptions(max_request_body_bytes=-1))
  catch {
    @crescent.NativeServeError::InvalidMaxRequestBodyBytes(-1) => ()
    err => fail("unexpected invalid max_request_body_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject max_request_body_bytes=-1")
  }
}

///|
async test "serve_on_until rejects negative max_request_body_bytes" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve_on(
      server,
      shutdown~,
      options=NativeServeOptions(max_request_body_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidMaxRequestBodyBytes(-1) => ()
    err =>
      fail("unexpected serve_on_until max_request_body_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve_on_until to reject max_request_body_bytes=-1")
  }
}

///|
async test "serve rejects negative max_request_body_bytes" {
  let app = @crescent.App()
  try
    app.serve(port=0, options=NativeServeOptions(max_request_body_bytes=-1))
  catch {
    @crescent.NativeServeError::InvalidMaxRequestBodyBytes(-1) => ()
    err => fail("unexpected invalid max_request_body_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve to reject max_request_body_bytes=-1")
  }
}

///|
async test "serve_on rejects non-positive request_body_read_timeout_ms" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(
      server,
      options=NativeServeOptions(request_body_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidRequestBodyReadTimeoutMs(0) => ()
    err => fail("unexpected invalid request_body_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject request_body_read_timeout_ms=0")
  }
}

///|
async test "serve_on_until rejects non-positive request_body_read_timeout_ms" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve_on(
      server,
      shutdown~,
      options=NativeServeOptions(request_body_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidRequestBodyReadTimeoutMs(0) => ()
    err =>
      fail(
        "unexpected serve_on_until request_body_read_timeout_ms error: \{err}",
      )
  } noraise {
    _ =>
      fail("expected serve_on_until to reject request_body_read_timeout_ms=0")
  }
}

///|
async test "serve rejects non-positive request_body_read_timeout_ms" {
  let app = @crescent.App()
  try
    app.serve(
      port=0,
      options=NativeServeOptions(request_body_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidRequestBodyReadTimeoutMs(0) => ()
    err => fail("unexpected invalid request_body_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve to reject request_body_read_timeout_ms=0")
  }
}

///|
async test "serve_until rejects non-positive request_body_read_timeout_ms" {
  let app = @crescent.App()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve(
      port=0,
      shutdown~,
      options=NativeServeOptions(request_body_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidRequestBodyReadTimeoutMs(0) => ()
    err =>
      fail("unexpected serve_until request_body_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve_until to reject request_body_read_timeout_ms=0")
  }
}

///|
async test "serve_on rejects non-positive websocket_outgoing_queue_capacity" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(
      server,
      options=NativeServeOptions(websocket_outgoing_queue_capacity=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketOutgoingQueueCapacity(0) => ()
    err =>
      fail("unexpected invalid websocket_outgoing_queue_capacity error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject websocket_outgoing_queue_capacity=0")
  }
}

///|
async test "serve_on_until rejects non-positive websocket_outgoing_queue_capacity" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve_on(
      server,
      shutdown~,
      options=NativeServeOptions(websocket_outgoing_queue_capacity=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketOutgoingQueueCapacity(0) => ()
    err =>
      fail(
        "unexpected serve_on_until websocket_outgoing_queue_capacity error: \{err}",
      )
  } noraise {
    _ =>
      fail(
        "expected serve_on_until to reject websocket_outgoing_queue_capacity=0",
      )
  }
}

///|
async test "serve rejects non-positive websocket_outgoing_queue_capacity" {
  let app = @crescent.App()
  try
    app.serve(
      port=0,
      options=NativeServeOptions(websocket_outgoing_queue_capacity=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketOutgoingQueueCapacity(0) => ()
    err =>
      fail("unexpected invalid websocket_outgoing_queue_capacity error: \{err}")
  } noraise {
    _ => fail("expected serve to reject websocket_outgoing_queue_capacity=0")
  }
}

///|
async test "serve_until rejects non-positive websocket_outgoing_queue_capacity" {
  let app = @crescent.App()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve(
      port=0,
      shutdown~,
      options=NativeServeOptions(websocket_outgoing_queue_capacity=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketOutgoingQueueCapacity(0) => ()
    err =>
      fail(
        "unexpected serve_until websocket_outgoing_queue_capacity error: \{err}",
      )
  } noraise {
    _ =>
      fail("expected serve_until to reject websocket_outgoing_queue_capacity=0")
  }
}

///|
async test "serve_on rejects non-positive websocket_read_timeout_ms" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(
      server,
      options=NativeServeOptions(websocket_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketReadTimeoutMs(0) => ()
    err => fail("unexpected invalid websocket_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject websocket_read_timeout_ms=0")
  }
}

///|
async test "serve_on_until rejects non-positive websocket_read_timeout_ms" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve_on(
      server,
      shutdown~,
      options=NativeServeOptions(websocket_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketReadTimeoutMs(0) => ()
    err =>
      fail("unexpected serve_on_until websocket_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve_on_until to reject websocket_read_timeout_ms=0")
  }
}

///|
async test "serve rejects non-positive websocket_read_timeout_ms" {
  let app = @crescent.App()
  try
    app.serve(port=0, options=NativeServeOptions(websocket_read_timeout_ms=0))
  catch {
    @crescent.NativeServeError::InvalidWebSocketReadTimeoutMs(0) => ()
    err => fail("unexpected invalid websocket_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve to reject websocket_read_timeout_ms=0")
  }
}

///|
async test "serve_until rejects non-positive websocket_read_timeout_ms" {
  let app = @crescent.App()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve(
      port=0,
      shutdown~,
      options=NativeServeOptions(websocket_read_timeout_ms=0),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketReadTimeoutMs(0) => ()
    err =>
      fail("unexpected serve_until websocket_read_timeout_ms error: \{err}")
  } noraise {
    _ => fail("expected serve_until to reject websocket_read_timeout_ms=0")
  }
}

///|
async test "serve_on rejects negative websocket_max_message_bytes" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  try
    app.serve_on(
      server,
      options=NativeServeOptions(websocket_max_message_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketMaxMessageBytes(-1) => ()
    err => fail("unexpected invalid websocket_max_message_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve_on to reject websocket_max_message_bytes=-1")
  }
}

///|
async test "serve_on_until rejects negative websocket_max_message_bytes" {
  let app = @crescent.App()
  let server = allocate_test_server()
  defer server.close()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve_on(
      server,
      shutdown~,
      options=NativeServeOptions(websocket_max_message_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketMaxMessageBytes(-1) => ()
    err =>
      fail(
        "unexpected serve_on_until websocket_max_message_bytes error: \{err}",
      )
  } noraise {
    _ =>
      fail("expected serve_on_until to reject websocket_max_message_bytes=-1")
  }
}

///|
async test "serve rejects negative websocket_max_message_bytes" {
  let app = @crescent.App()
  try
    app.serve(
      port=0,
      options=NativeServeOptions(websocket_max_message_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketMaxMessageBytes(-1) => ()
    err => fail("unexpected invalid websocket_max_message_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve to reject websocket_max_message_bytes=-1")
  }
}

///|
async test "serve_until rejects negative websocket_max_message_bytes" {
  let app = @crescent.App()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve(
      port=0,
      shutdown~,
      options=NativeServeOptions(websocket_max_message_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidWebSocketMaxMessageBytes(-1) => ()
    err =>
      fail("unexpected serve_until websocket_max_message_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve_until to reject websocket_max_message_bytes=-1")
  }
}

///|
async test "serve_on times out slow request bodies" {
  let app = @crescent.App()
  let handled : Ref[Int32] = Ref(0)
  app.post("/body", event => {
    handled.val += 1
    event.req.raw_body
  })
  app.get("/healthy", _ => "ok")
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(
        server,
        options=NativeServeOptions(request_body_read_timeout_ms=50),
      )
    })
    wait_until_ready(port)

    let addr = @socket.Addr::parse("127.0.0.1:\{port}") catch {
      _ => fail("invalid slow-upload address")
    }
    let client = @socket.Tcp::connect(addr)
    defer client.close()
    client.write(
      b"POST /body HTTP/1.1\r\nHost: localhost\r\nContent-Length: 7\r\nConnection: close\r\n\r\nmoo",
    )
    @async.sleep(150)
    let (headers, body) = read_raw_http_response(client)
    inspect(
      headers.has_prefix("HTTP/1.1 408 RequestTimeout").to_string(),
      content="true",
    )
    inspect(
      raw_header_value(headers, "Connection").unwrap_or(""),
      content="close",
    )
    assert_eq(raw_header_value(headers, "Transfer-Encoding"), None)
    assert_eq(raw_header_value(headers, "Content-Length"), Some("15"))
    inspect(body.trim(chars="\r\n"), content="Request Timeout")
    assert_eq(handled.val, 0)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_until rejects negative max_request_body_bytes" {
  let app = @crescent.App()
  let shutdown = @async.Queue(kind=Unbounded)
  try
    app.serve(
      port=0,
      shutdown~,
      options=NativeServeOptions(max_request_body_bytes=-1),
    )
  catch {
    @crescent.NativeServeError::InvalidMaxRequestBodyBytes(-1) => ()
    err => fail("unexpected serve_until max_request_body_bytes error: \{err}")
  } noraise {
    _ => fail("expected serve_until to reject max_request_body_bytes=-1")
  }
}

///|
async test "serve_on preserves head content-length for oversized requests" {
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.get("/body", _ => "body")
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => {
      app.serve_on(server, options=NativeServeOptions(max_request_body_bytes=4))
    })
    wait_until_ready(port)

    let headers = issue_raw_request_headers(
      port, "HEAD /body HTTP/1.1\r\nHost: localhost\r\nContent-Length: 7\r\nConnection: close\r\n\r\nmoonbit",
    )
    inspect(
      headers.has_prefix("HTTP/1.1 413 RequestEntityTooLarge").to_string(),
      content="true",
    )
    inspect(
      raw_header_value(headers, "Connection").unwrap_or(""),
      content="close",
    )
    inspect(
      raw_header_value(headers, "Content-Length").unwrap_or(""),
      content="24",
    )
    inspect(
      raw_header_value(headers, "Transfer-Encoding").unwrap_or(""),
      content="",
    )

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve matches middleware base paths by segment boundary" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.use_middleware(
    (event, next) => {
      log.push(event.req.path())
      next()
    },
    base_path="/api/",
  )
  app.get("/api", _ => "api-root")
  app.get("/api/", _ => "api-root-slash")
  app.get("/api/users", _ => "api")
  app.get("/apiary", _ => "apiary")
  with_test_server(app, port => {
    let (api_root_response, api_root_body) = @http.get(
      localhost_url(port, "/api?role=admin"),
    )
    assert_eq(api_root_response.code, 200)
    inspect(api_root_body.text(), content="api-root")

    let (api_root_slash_response, api_root_slash_body) = @http.get(
      localhost_url(port, "/api/?role=admin"),
    )
    assert_eq(api_root_slash_response.code, 200)
    inspect(api_root_slash_body.text(), content="api-root-slash")

    let (api_response, api_body) = @http.get(
      localhost_url(port, "/api/users?role=admin"),
    )
    assert_eq(api_response.code, 200)
    inspect(api_body.text(), content="api")

    let (apiary_response, apiary_body) = @http.get(
      localhost_url(port, "/apiary?role=admin"),
    )
    assert_eq(apiary_response.code, 200)
    inspect(apiary_body.text(), content="apiary")

    inspect(log.join(","), content="/api,/api/,/api/users")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until stops on shutdown signal" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Blocking(0))
    let task = group.spawn(no_wait=true, () => app.serve_on(server, shutdown~))
    wait_until_ready(port)

    let (response, body) = @http.get(localhost_url(port, "/__app_ready"))
    assert_eq(response.code, 200)
    inspect(body.text(), content="ready")

    shutdown.put(())

    match @async.with_timeout_opt(200, () => task.wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for serve_on_until to stop after shutdown signal",
        )
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until broadcasts shutdown when the queue is closed" {
  let app1 = @crescent.App()
  let app2 = @crescent.App()
  app1.get("/__app_ready", _ => "ready")
  app2.get("/__app_ready", _ => "ready")
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Blocking(0))
    let task1 = group.spawn(no_wait=true, () => {
      app1.serve_on(server1, shutdown~)
    })
    let task2 = group.spawn(no_wait=true, () => {
      app2.serve_on(server2, shutdown~)
    })
    wait_until_ready(port1)
    wait_until_ready(port2)

    shutdown.close()

    match @async.with_timeout_opt(200, () => task1.wait()) {
      Some(_) => ()
      None =>
        fail("timed out waiting for the first server to stop after queue close")
    }
    match @async.with_timeout_opt(200, () => task2.wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for the second server to stop after queue close",
        )
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_until binds by port and stops on shutdown signal" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  let start_offset = @async.now().to_int() % 20_000
  for attempt = 0; attempt < 2_048; attempt = attempt + 1 {
    let port = 40_000 + (start_offset + attempt) % 20_000
    let mut started = false
    @async.with_task_group(group => {
      let shutdown = @async.Queue(kind=Unbounded)
      let task = group.spawn(no_wait=true, allow_failure=true, () => {
        app.serve(port~, shutdown~)
      })
      try @async.with_timeout_opt(50, () => task.wait()) catch {
        @os_error.OsError(AccessDenied, ..)
        | @os_error.OsError(_, raw_code=1, ..) => raise SocketBindUnavailable
        @os_error.OsError(_, raw_code=48 | 98 | 10048, ..) => ()
        err => raise err
      } noraise {
        Some(_) => fail("serve_until exited before shutdown signal")
        None => {
          wait_until_ready(port)
          let (response, body) = @http.get(localhost_url(port, "/__app_ready"))
          assert_eq(response.code, 200)
          inspect(body.text(), content="ready")
          shutdown.put(())
          match @async.with_timeout_opt(200, () => task.wait()) {
            Some(_) => started = true
            None =>
              fail(
                "timed out waiting for serve_until to stop after shutdown signal",
              )
          }
        }
      }
    }) catch {
      SocketBindUnavailable => return
      err => raise err
    }
    if started {
      return
    }
  }
  return
}

///|
async test "serve mounts static assets by prefix" {
  let app = @crescent.App()
  app.static_assets("/assets", TestStaticProvider::{ })
  with_test_server(app, port => {
    let (response1, body1) = @http.get(localhost_url(port, "/assets/hello.txt"))
    assert_eq(response1.code, 200)
    assert_eq(
      response1.headers.get("content-type"),
      Some("text/plain; charset=utf-8"),
    )
    inspect(body1.text(), content="hi")

    let (response2, body2) = @http.get(localhost_url(port, "/assets"))
    assert_eq(response2.code, 200)
    inspect(body2.text(), content="index")

    let (response3, body3) = @http.get(
      localhost_url(port, "/assets/hello.txt?v=1"),
    )
    assert_eq(response3.code, 200)
    inspect(body3.text(), content="hi")

    let (response4, body4) = @http.get(localhost_url(port, "/assets?v=1"))
    assert_eq(response4.code, 200)
    inspect(body4.text(), content="index")

    let (response5, body5) = @http.get(localhost_url(port, "/assets/?v=1"))
    assert_eq(response5.code, 200)
    inspect(body5.text(), content="index")

    let (response6, _body6) = @http.post_text(
      localhost_url(port, "/assets/hello.txt"),
      "",
    )
    assert_eq(response6.code, 405)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve serves static assets from the root mount" {
  let app = @crescent.App()
  app.static_assets("", TestStaticProvider::{ })
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    group.spawn_bg(no_wait=true, () => app.serve_on(server))
    @async.retry(FixedDelay(20), max_retry=50, () => {
      let (response, _body) = @http.get(localhost_url(port, "/"))
      guard response.code == 200 else { raise ServerNotReady }
    })

    let (index_response, index_body) = @http.get(localhost_url(port, "/"))
    assert_eq(index_response.code, 200)
    inspect(index_body.text(), content="index")

    let (file_response, file_body) = @http.get(
      localhost_url(port, "/hello.txt"),
    )
    assert_eq(file_response.code, 200)
    inspect(file_body.text(), content="hi")

    let (missing_response, missing_body) = @http.get(
      localhost_url(port, "/missing.txt"),
    )
    assert_eq(missing_response.code, 404)
    inspect(missing_body.text().trim(chars="\r\n"), content="Not Found")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve normalizes trailing-slash static mounts" {
  let app = @crescent.App()
  app.static_assets("/assets/", TestStaticProvider::{ })
  with_test_server(app, port => {
    let (index_response, index_body) = @http.get(localhost_url(port, "/assets"))
    assert_eq(index_response.code, 200)
    inspect(index_body.text(), content="index")

    let (slash_response, slash_body) = @http.get(
      localhost_url(port, "/assets/"),
    )
    assert_eq(slash_response.code, 200)
    inspect(slash_body.text(), content="index")

    let (file_response, file_body) = @http.get(
      localhost_url(port, "/assets/hello.txt"),
    )
    assert_eq(file_response.code, 200)
    inspect(file_body.text(), content="hi")

    let (missing_response, missing_body) = @http.get(
      localhost_url(port, "/assetsx"),
    )
    assert_eq(missing_response.code, 404)
    inspect(missing_body.text().trim(chars="\r\n"), content="Not Found")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve preserves content-encoding for encoded static assets" {
  let app = @crescent.App()
  app.static_assets("/assets", EncodedStaticProvider::{ })
  with_test_server(app, port => {
    let (get_response, get_body) = issue_request(
      port,
      Get,
      "/assets/hello.txt",
      headers={ "Accept-Encoding": "gzip" },
    )
    assert_eq(get_response.code, 200)
    assert_eq(get_response.headers.get("content-encoding"), Some("gzip"))
    assert_eq(get_body, b"encoded")

    let (head_response, head_body) = issue_request(
      port,
      Head,
      "/assets/hello.txt",
      headers={ "Accept-Encoding": "gzip" },
    )
    assert_eq(head_response.code, 200)
    assert_eq(head_response.headers.get("content-encoding"), Some("gzip"))
    assert_eq(head_response.headers.get("content-length"), Some("7"))
    assert_eq(head_body, b"")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve preserves vary and last-modified on conditional static responses" {
  let app = @crescent.App()
  app.static_assets("/assets", EncodedStaticProvider::{ })
  with_test_server(app, port => {
    let (get_response, get_body) = issue_request(
      port,
      Get,
      "/assets/hello.txt",
      headers={ "Accept-Encoding": "gzip" },
    )
    assert_eq(get_response.code, 200)
    assert_eq(get_body, b"encoded")
    assert_eq(get_response.headers.get("vary"), Some("Accept-Encoding"))
    let etag = get_response.headers.get("etag").unwrap_or("")
    let last_modified = get_response.headers.get("last-modified").unwrap_or("")
    guard etag != "" else {
      fail("expected encoded asset response to emit an ETag")
    }
    guard last_modified != "" else {
      fail("expected encoded asset response to emit Last-Modified")
    }

    let (etag_response, etag_body) = issue_request(
      port,
      Get,
      "/assets/hello.txt",
      headers={ "Accept-Encoding": "gzip", "If-None-Match": etag },
    )
    assert_eq(etag_response.code, 304)
    assert_eq(etag_body, b"")
    assert_eq(etag_response.headers.get("vary"), Some("Accept-Encoding"))
    assert_eq(etag_response.headers.get("etag"), Some(etag))
    assert_eq(etag_response.headers.get("last-modified"), Some(last_modified))

    let (ims_response, ims_body) = issue_request(
      port,
      Get,
      "/assets/hello.txt",
      headers={ "Accept-Encoding": "gzip", "If-Modified-Since": last_modified },
    )
    assert_eq(ims_response.code, 304)
    assert_eq(ims_body, b"")
    assert_eq(ims_response.headers.get("vary"), Some("Accept-Encoding"))
    assert_eq(ims_response.headers.get("etag"), Some(etag))
    assert_eq(ims_response.headers.get("last-modified"), Some(last_modified))

    let (precedence_response, precedence_body) = issue_request(
      port,
      Get,
      "/assets/hello.txt",
      headers={
        "Accept-Encoding": "gzip",
        "If-None-Match": "\"miss\"",
        "If-Modified-Since": last_modified,
      },
    )
    assert_eq(precedence_response.code, 200)
    assert_eq(precedence_body, b"encoded")
    assert_eq(precedence_response.headers.get("vary"), Some("Accept-Encoding"))
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve writes cookie headers" {
  let app = @crescent.App()
  app.get("/cookie", event => {
    event.res.set_cookie("session", "abc", path="/", http_only=true)
    "ok"
  })
  with_test_server(app, port => {
    let (headers, body) = issue_raw_request_response(
      port, "GET /cookie HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    assert_true(headers.has_prefix("HTTP/1.1 200 OK"))
    inspect(body.trim(chars="\r\n"), content="ok")
    inspect(
      raw_header_value(headers, "Set-Cookie").unwrap_or(""),
      content="session=abc; Path=/; HttpOnly",
    )
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve preserves explicit content-type headers without duplicates" {
  let app = @crescent.App()
  app.get("/custom", event => {
    event.res.headers.set("content-type", "application/custom")
    "ok"
  })
  app.get("/override", event => {
    event.res.headers.set("content-type", "text/plain; charset=latin1")
    @crescent.HttpResponse(status_code=OK, headers={
      "Content-Type": "application/json",
    }).body("{}")
  })
  with_test_server(app, port => {
    let custom_headers = issue_raw_request_headers(
      port, "GET /custom HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    assert_true(custom_headers.has_prefix("HTTP/1.1 200 "))
    assert_eq(
      raw_header_value(custom_headers, "content-type"),
      Some("application/custom"),
    )
    assert_eq(raw_header_count(custom_headers, "content-type"), 1)

    let override_headers = issue_raw_request_headers(
      port, "GET /override HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    assert_true(override_headers.has_prefix("HTTP/1.1 200 "))
    assert_eq(
      raw_header_value(override_headers, "content-type"),
      Some("application/json"),
    )
    assert_eq(raw_header_count(override_headers, "content-type"), 1)
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve handles head fallback, method not allowed, and options" {
  let app = @crescent.App()
  app.get("/resource", event => {
    event.res.headers.set("X-Reply", "get")
    "payload"
  })
  app.get("/empty", _ => "")
  app.post("/resource", _ => {
    @crescent.HttpResponse(status_code=Created).body("created")
  })
  app.head("/override", event => {
    event.res.headers.set("X-Reply", "head")
    @crescent.HttpResponse(status_code=OK).body("override")
  })
  app.get("/override", event => {
    event.res.headers.set("X-Reply", "get")
    @crescent.HttpResponse(status_code=OK).body("get-body")
  })
  with_test_server(app, port => {
    let (head_response, head_body) = issue_request(port, Head, "/resource")
    assert_eq(head_response.code, 200)
    assert_eq(head_body, b"")
    inspect(head_response.headers.get("x-reply").unwrap_or(""), content="get")
    inspect(
      head_response.headers.get("content-length").unwrap_or(""),
      content="7",
    )

    let (override_response, override_body) = issue_request(
      port,
      Head,
      "/override",
    )
    assert_eq(override_response.code, 200)
    assert_eq(override_body, b"")
    inspect(
      override_response.headers.get("x-reply").unwrap_or(""),
      content="head",
    )
    inspect(
      override_response.headers.get("content-length").unwrap_or(""),
      content="8",
    )

    let (empty_head_response, empty_head_body) = issue_request(
      port,
      Head,
      "/empty",
    )
    assert_eq(empty_head_response.code, 200)
    assert_eq(empty_head_body, b"")
    inspect(
      empty_head_response.headers.get("content-length").unwrap_or(""),
      content="0",
    )

    let (method_response, method_body) = issue_request(port, Put, "/resource")
    assert_eq(method_response.code, 405)
    inspect(
      @utf8.decode(method_body) catch {
        _ => ""
      },
      content="Method Not Allowed",
    )
    inspect(
      method_response.headers.get("allow").unwrap_or(""),
      content="GET, HEAD, POST",
    )

    let (options_response, options_body) = issue_request(
      port,
      Options,
      "/resource",
    )
    assert_eq(options_response.code, 204)
    assert_eq(options_body, b"")
    inspect(
      options_response.headers.get("allow").unwrap_or(""),
      content="GET, HEAD, POST, OPTIONS",
    )

    let (missing_response, missing_body) = issue_request(
      port,
      Delete,
      "/missing",
    )
    assert_eq(missing_response.code, 404)
    inspect(@utf8.decode(missing_body) catch { _ => "" }, content="Not Found")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve binds by port and dispatches trace and connect routes" {
  let app = @crescent.App()
  app.trace("/trace", _ => @crescent.HttpResponse(status_code=OK).body("trace"))
  app.connect("/connect", _ => {
    @crescent.HttpResponse(status_code=OK)
    .header("X-Route", "connect")
    .body("connect")
  })
  with_port_bound_test_server(app, port => {
    let (trace_response, trace_body) = issue_request(port, Trace, "/trace")
    assert_eq(trace_response.code, 200)
    inspect(@utf8.decode(trace_body) catch { _ => "" }, content="trace")

    let (connect_response, connect_body) = issue_request(
      port,
      Connect,
      "/connect",
    )
    assert_eq(connect_response.code, 200)
    assert_eq(connect_response.headers.get("x-route"), Some("connect"))
    assert_eq(connect_body, b"")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve does not overmatch non-terminal double wildcards" {
  let app = @crescent.App()
  app.get("/files/**/meta", _ => "meta")
  app.post("/files/**/upload", _ => "upload")
  with_test_server(app, port => {
    let (meta_response, meta_body) = @http.get(
      localhost_url(port, "/files/a/b/meta"),
    )
    assert_eq(meta_response.code, 200)
    inspect(meta_body.text(), content="meta")

    let (missing_get_response, missing_get_body) = @http.get(
      localhost_url(port, "/files/a/b/raw"),
    )
    assert_eq(missing_get_response.code, 404)
    inspect(missing_get_body.text(), content="Not Found")

    let (short_get_response, short_get_body) = @http.get(
      localhost_url(port, "/files"),
    )
    assert_eq(short_get_response.code, 404)
    inspect(short_get_body.text(), content="Not Found")

    let (missing_put_response, missing_put_body) = issue_request(
      port,
      Put,
      "/files/a/b/raw",
    )
    assert_eq(missing_put_response.code, 404)
    inspect(
      @utf8.decode(missing_put_body) catch {
        _ => ""
      },
      content="Not Found",
    )

    let (missing_options_response, missing_options_body) = issue_request(
      port,
      Options,
      "/files/a/b/raw",
    )
    assert_eq(missing_options_response.code, 404)
    inspect(
      @utf8.decode(missing_options_body) catch {
        _ => ""
      },
      content="Not Found",
    )

    let (short_options_response, short_options_body) = issue_request(
      port,
      Options,
      "/files",
    )
    assert_eq(short_options_response.code, 404)
    inspect(
      @utf8.decode(short_options_body) catch {
        _ => ""
      },
      content="Not Found",
    )
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve handles websocket text and binary messages" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, msg) =>
        match msg {
          Text(text) => peer.text("echo:\{text}")
          Binary(bytes) => peer.binary(bytes)
        }
      Close(_) => log.push("close")
    }
  })
  with_test_server(app, port => {
    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()

    client.send_text("moonbit")
    let text_reply = client.recv()
    debug_inspect(text_reply.kind, content="Text")
    inspect(text_reply.text.read_all(), content="echo:moonbit")

    client.send_binary(b"bytes")
    let binary_reply = client.recv()
    debug_inspect(binary_reply.kind, content="Binary")
    inspect(binary_reply.text.read_all(), content="bytes")

    client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard log.contains("open") && log.contains("close") else {
        raise ServerNotReady
      }
    })
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve drops oldest buffered websocket messages on overflow when configured" {
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(peer) => {
        peer.text("one")
        peer.text("two")
        peer.text("three")
      }
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(
      websocket_outgoing_queue_capacity=2,
      websocket_overflow_policy=DropOldest,
    ),
    port => {
      let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer client.close()

      inspect(client.recv().text.read_all(), content="two")
      inspect(client.recv().text.read_all(), content="three")
      debug_inspect(
        @async.with_timeout_opt(100, () => client.recv().text.read_all()),
        content="None",
      )

      client.send_close()
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve drops oldest buffered websocket messages by default" {
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(peer) => {
        peer.text("one")
        peer.text("two")
        peer.text("three")
      }
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_outgoing_queue_capacity=2),
    port => {
      let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer client.close()

      inspect(client.recv().text.read_all(), content="two")
      inspect(client.recv().text.read_all(), content="three")
      debug_inspect(
        @async.with_timeout_opt(100, () => client.recv().text.read_all()),
        content="None",
      )

      client.send_close()
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve drops latest buffered websocket messages on overflow when configured" {
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(peer) => {
        peer.text("one")
        peer.text("two")
        peer.text("three")
      }
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(
      websocket_outgoing_queue_capacity=2,
      websocket_overflow_policy=DropLatest,
    ),
    port => {
      let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer client.close()

      inspect(client.recv().text.read_all(), content="one")
      inspect(client.recv().text.read_all(), content="two")
      debug_inspect(
        @async.with_timeout_opt(100, () => client.recv().text.read_all()),
        content="None",
      )

      client.send_close()
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve closes websocket clients after read timeout between messages" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, Text(text)) => peer.text("echo:\{text}")
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_read_timeout_ms=50),
    port => {
      let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer client.close()

      client.send_text("ping")
      inspect(client.recv().text.read_all(), content="echo:ping")

      try
        @async.with_timeout_opt(250, () => client.recv().text.read_all())
      catch {
        @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
          inspect(reason, content="websocket read timeout")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected websocket read timeout close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail("expected websocket read timeout closure, got error: \{err}")
      } noraise {
        Some(text) =>
          fail("expected websocket read timeout closure, got text: \{text}")
        None => fail("timed out waiting for websocket read timeout closure")
      }

      @async.retry(FixedDelay(20), max_retry=50, () => {
        guard log.contains("open") && log.contains("close") else {
          raise ServerNotReady
        }
      })

      let (healthy_response, healthy_body) = @http.get(
        localhost_url(port, "/healthy"),
      )
      assert_eq(healthy_response.code, 200)
      inspect(healthy_body.text(), content="ok")
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve closes oversized websocket text messages and stays healthy" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, Text(text)) => {
        log.push("text:\{text}")
        peer.text("echo:\{text}")
      }
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_max_message_bytes=4),
    port => {
      let oversized_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer oversized_client.close()

      oversized_client.send_text("12345")
      try
        @async.with_timeout_opt(300, () => {
          oversized_client.recv().text.read_all()
        })
      catch {
        @websocket.ConnectionClosed(MessageTooBig, Some(reason)) =>
          inspect(reason, content="websocket message too big")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected oversized websocket text close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail("expected oversized websocket text closure, got error: \{err}")
      } noraise {
        Some(text) =>
          fail("expected oversized websocket text closure, got text: \{text}")
        None => fail("timed out waiting for oversized websocket text closure")
      }

      @async.retry(FixedDelay(20), max_retry=50, () => {
        guard log.contains("open") && log.contains("close") else {
          raise ServerNotReady
        }
        guard !log.contains("text:12345") else {
          fail("oversized websocket text message reached the handler")
        }
      })

      let healthy_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer healthy_client.close()

      healthy_client.send_text("1234")
      inspect(healthy_client.recv().text.read_all(), content="echo:1234")
      healthy_client.send_close()

      let (healthy_response, healthy_body) = @http.get(
        localhost_url(port, "/healthy"),
      )
      assert_eq(healthy_response.code, 200)
      inspect(healthy_body.text(), content="ok")
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve closes oversized websocket binary messages" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, Binary(bytes)) => {
        log.push("binary:\{bytes.length()}")
        peer.binary(bytes)
      }
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_max_message_bytes=4),
    port => {
      let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer client.close()

      client.send_binary([0, 1, 2, 3, 4])
      try @async.with_timeout_opt(300, () => client.recv().read_all()) catch {
        @websocket.ConnectionClosed(MessageTooBig, Some(reason)) =>
          inspect(reason, content="websocket message too big")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected oversized websocket binary close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail("expected oversized websocket binary closure, got error: \{err}")
      } noraise {
        Some(bytes) =>
          fail(
            "expected oversized websocket binary closure, got \{bytes.length()} bytes",
          )
        None => fail("timed out waiting for oversized websocket binary closure")
      }

      @async.retry(FixedDelay(20), max_retry=50, () => {
        guard log.contains("open") && log.contains("close") else {
          raise ServerNotReady
        }
        guard !log.contains("binary:5") else {
          fail("oversized websocket binary message reached the handler")
        }
      })
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve treats websocket_max_message_bytes=0 as empty-message only" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, Text(text)) => {
        log.push("text:\{text.length()}")
        peer.text("text:\{text.length()}")
      }
      Message(peer, Binary(bytes)) => {
        log.push("binary:\{bytes.length()}")
        peer.text("binary:\{bytes.length()}")
      }
      Close(_) => log.push("close")
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_max_message_bytes=0),
    port => {
      let empty_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer empty_client.close()

      empty_client.send_text("")
      inspect(empty_client.recv().text.read_all(), content="text:0")

      empty_client.send_binary(b"")
      inspect(empty_client.recv().text.read_all(), content="binary:0")
      empty_client.send_close()

      let oversized_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer oversized_client.close()

      oversized_client.send_text("x")
      try
        @async.with_timeout_opt(300, () => {
          oversized_client.recv().text.read_all()
        })
      catch {
        @websocket.ConnectionClosed(MessageTooBig, Some(reason)) =>
          inspect(reason, content="websocket message too big")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected zero-limit websocket close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err => fail("expected zero-limit websocket closure, got error: \{err}")
      } noraise {
        Some(text) =>
          fail("expected zero-limit websocket closure, got text: \{text}")
        None => fail("timed out waiting for zero-limit websocket closure")
      }

      let oversized_binary_client = @websocket.connect(
        "ws://127.0.0.1:\{port}/ws",
      )
      defer oversized_binary_client.close()

      oversized_binary_client.send_binary([0])
      try
        @async.with_timeout_opt(300, () => {
          oversized_binary_client.recv().text.read_all()
        })
      catch {
        @websocket.ConnectionClosed(MessageTooBig, Some(reason)) =>
          inspect(reason, content="websocket message too big")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected zero-limit websocket binary close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail(
            "expected zero-limit websocket binary closure, got error: \{err}",
          )
      } noraise {
        Some(text) =>
          fail(
            "expected zero-limit websocket binary closure, got text: \{text}",
          )
        None =>
          fail("timed out waiting for zero-limit websocket binary closure")
      }

      let healthy_ws_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer healthy_ws_client.close()

      healthy_ws_client.send_text("")
      inspect(healthy_ws_client.recv().text.read_all(), content="text:0")
      healthy_ws_client.send_close()

      @async.retry(FixedDelay(20), max_retry=50, () => {
        guard log.contains("text:0") &&
          log.contains("binary:0") &&
          log.contains("close") else {
          raise ServerNotReady
        }
        guard !log.contains("text:1") else {
          fail("non-empty websocket message passed through zero-byte limit")
        }
        guard !log.contains("binary:1") else {
          fail("non-empty websocket binary passed through zero-byte limit")
        }
      })

      let (healthy_response, healthy_body) = @http.get(
        localhost_url(port, "/healthy"),
      )
      assert_eq(healthy_response.code, 200)
      inspect(healthy_body.text(), content="ok")
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve enforces websocket_max_message_bytes across multiple reads" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Message(peer, Text(text)) => {
        log.push("text:\{text.length()}")
        peer.text(text.length().to_string())
      }
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server_options(
    app,
    options=NativeServeOptions(websocket_max_message_bytes=1536),
    port => {
      let oversized_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer oversized_client.close()

      oversized_client.send_text(repeated_ascii_text("a", 1537))
      try
        @async.with_timeout_opt(300, () => {
          oversized_client.recv().text.read_all()
        })
      catch {
        @websocket.ConnectionClosed(MessageTooBig, Some(reason)) =>
          inspect(reason, content="websocket message too big")
        @websocket.ConnectionClosed(code, reason) =>
          fail(
            "expected multi-read websocket limit close code, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        err =>
          fail("expected multi-read websocket limit closure, got error: \{err}")
      } noraise {
        Some(text) =>
          fail("expected multi-read websocket limit closure, got text: \{text}")
        None => fail("timed out waiting for multi-read websocket limit closure")
      }

      @async.retry(FixedDelay(20), max_retry=50, () => {
        guard log.contains("open") && log.contains("close") else {
          raise ServerNotReady
        }
        guard !log.contains("text:1537") else {
          fail("oversized multi-read websocket message reached the handler")
        }
      })

      let exact_limit_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
      defer exact_limit_client.close()

      exact_limit_client.send_text(repeated_ascii_text("a", 1536))
      inspect(exact_limit_client.recv().text.read_all(), content="1536")
      exact_limit_client.send_close()
    },
  ) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve rejects websocket upgrades for http-only routes" {
  let handled : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.get("/ws", _ => {
    handled.val += 1
    "http route"
  })
  app.get("/healthy", _ => "ok")
  with_test_server(app, port => {
    let (upgrade_headers, upgrade_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
    )
    assert_true(upgrade_headers.has_prefix("HTTP/1.1 404 "))
    assert_eq(
      raw_header_value(upgrade_headers, "content-type"),
      Some("text/plain; charset=utf-8"),
    )
    assert_eq(raw_header_value(upgrade_headers, "connection"), Some("close"))
    inspect(upgrade_body, content="Not Found")
    assert_eq(handled.val, 0)

    let (tabbed_upgrade_headers, tabbed_upgrade_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: keep-alive,\tUpgrade\t\r\nUpgrade: \tWebSocket\t\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
    )
    assert_true(tabbed_upgrade_headers.has_prefix("HTTP/1.1 404 "))
    inspect(tabbed_upgrade_body, content="Not Found")
    assert_eq(handled.val, 0)

    let (header_only_response, header_only_body) = issue_request(
      port,
      Get,
      "/ws",
      headers={ "Upgrade": "websocket" },
    )
    assert_eq(header_only_response.code, 200)
    inspect(
      @utf8.decode(header_only_body) catch {
        _ => ""
      },
      content="http route",
    )
    assert_eq(handled.val, 1)

    let (http_response, http_body) = @http.get(localhost_url(port, "/ws"))
    assert_eq(http_response.code, 200)
    inspect(http_body.text(), content="http route")
    assert_eq(handled.val, 2)

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve accepts padded websocket handshake headers on matched routes" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server(app, port => {
    let upgrade_headers = issue_raw_request_headers(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nCoNnEcTiOn: keep-alive,\tUpgrade\t\r\nUpGrAdE: \tWebSocket\t\r\nSeC-WeBsOcKeT-KeY: \tdGhlIHNhbXBsZSBub25jZQ==\t\r\nSeC-WeBsOcKeT-VeRsIoN: \t13\t\r\n\r\n",
    )
    assert_true(upgrade_headers.has_prefix("HTTP/1.1 101 "))
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard log.contains("open") && log.contains("close") else {
        raise ServerNotReady
      }
    })
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve rejects invalid websocket handshakes on matched routes and stays healthy" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => peer.text(text)
      Close(_) => closed.val += 1
      _ => ()
    }
  })
  with_test_server(app, port => {
    let (invalid_headers, invalid_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n\r\n",
    )
    assert_true(invalid_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(invalid_body.contains("Sec-WebSocket-Key"))
    assert_eq(opened.val, 0)
    assert_eq(closed.val, 0)

    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()

    client.send_text("ok")
    inspect(client.recv().text.read_all(), content="ok")
    client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve rejects unsupported websocket versions and non-get upgrades" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => peer.text(text)
      Close(_) => closed.val += 1
      _ => ()
    }
  })
  with_test_server(app, port => {
    let (version_headers, version_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: \t12\t\r\n\r\n",
    )
    assert_true(version_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(version_body.contains("version"))
    assert_eq(opened.val, 0)
    assert_eq(closed.val, 0)

    let (method_headers, method_body) = issue_raw_request_response(
      port, "POST /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nContent-Length: 4\r\n\r\ndata",
    )
    assert_true(method_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(method_body.contains("must be GET"))
    assert_eq(opened.val, 0)
    assert_eq(closed.val, 0)

    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()

    client.send_text("ok")
    inspect(client.recv().text.read_all(), content="ok")
    client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve closes the connection after rejected websocket upgrades" {
  let opened : Ref[Int32] = Ref(0)
  let closed : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => opened.val += 1
      Message(peer, Text(text)) => peer.text(text)
      Close(_) => closed.val += 1
      _ => ()
    }
  })
  with_test_server(app, port => {
    let addr = @socket.Addr::parse("127.0.0.1:\{port}") catch {
      _ => fail("invalid raw request address")
    }
    let client = @socket.Tcp::connect(addr)
    defer client.close()

    client.write(
      b"POST /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nContent-Length: 4\r\n\r\ndataGET /healthy HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )

    let (rejected_headers, rejected_body) = read_raw_http_response(client)
    assert_true(rejected_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(rejected_body.contains("must be GET"))
    assert_eq(opened.val, 0)
    assert_eq(closed.val, 0)

    let followup_headers = match client.read_until(b"\r\n\r\n") {
      Some(bytes) => @utf8.decode(bytes) catch { _ => "" }
      None => ""
    }
    assert_eq(followup_headers, "")

    let fresh_client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer fresh_client.close()

    fresh_client.send_text("ok")
    inspect(fresh_client.recv().text.read_all(), content="ok")
    fresh_client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard opened.val == 1 && closed.val == 1 else { raise ServerNotReady }
    })

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve rejects malformed websocket-like requests on websocket routes without stealing plain http" {
  let http_hits : Ref[Int32] = Ref(0)
  let ws_opened : Ref[Int32] = Ref(0)
  let ws_closed : Ref[Int32] = Ref(0)
  let app = @crescent.App()
  app.get("/ws", _ => {
    http_hits.val += 1
    "http route"
  })
  app.get("/healthy", _ => "ok")
  app.ws("/ws", event => {
    match event {
      Open(_) => ws_opened.val += 1
      Message(peer, Text(text)) => peer.text(text)
      Close(_) => ws_closed.val += 1
      _ => ()
    }
  })
  with_test_server(app, port => {
    let (plain_response, plain_body) = @http.get(localhost_url(port, "/ws"))
    assert_eq(plain_response.code, 200)
    inspect(plain_body.text(), content="http route")
    assert_eq(http_hits.val, 1)
    assert_eq(ws_opened.val, 0)
    assert_eq(ws_closed.val, 0)

    let (other_upgrade_headers, other_upgrade_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nUpgrade: h2c\r\n\r\n",
    )
    assert_true(other_upgrade_headers.has_prefix("HTTP/1.1 200 "))
    inspect(other_upgrade_body, content="http route")
    assert_eq(http_hits.val, 2)
    assert_eq(ws_opened.val, 0)
    assert_eq(ws_closed.val, 0)

    let (upgrade_only_headers, upgrade_only_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nConnection: close\r\n\r\n",
    )
    assert_true(upgrade_only_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(upgrade_only_body.contains("Connection"))
    assert_eq(http_hits.val, 2)
    assert_eq(ws_opened.val, 0)
    assert_eq(ws_closed.val, 0)

    let (connection_only_headers, connection_only_body) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
    )
    assert_true(connection_only_headers.has_prefix("HTTP/1.1 400 "))
    assert_true(connection_only_body.contains("Upgrade"))
    assert_eq(http_hits.val, 2)
    assert_eq(ws_opened.val, 0)
    assert_eq(ws_closed.val, 0)

    let (accept_only_headers, _) = issue_raw_request_response(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nSec-WebSocket-Accept: bogus\r\nConnection: close\r\n\r\n",
    )
    assert_true(accept_only_headers.has_prefix("HTTP/1.1 400 "))
    assert_eq(http_hits.val, 2)
    assert_eq(ws_opened.val, 0)
    assert_eq(ws_closed.val, 0)

    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()

    client.send_text("ok")
    inspect(client.recv().text.read_all(), content="ok")
    client.send_close()
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard ws_opened.val == 1 && ws_closed.val == 1 else {
        raise ServerNotReady
      }
    })

    let (healthy_response, healthy_body) = @http.get(
      localhost_url(port, "/healthy"),
    )
    assert_eq(healthy_response.code, 200)
    inspect(healthy_body.text(), content="ok")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve honors mixed-case static and websocket upgrade headers" {
  let log : Array[String] = []
  let app = @crescent.App()
  app.static_assets("/assets", EncodedStaticProvider::{ })
  app.ws("/ws", event => {
    match event {
      Open(_) => log.push("open")
      Close(_) => log.push("close")
      _ => ()
    }
  })
  with_test_server(app, port => {
    let encoded_headers = issue_raw_request_headers(
      port, "GET /assets/hello.txt HTTP/1.1\r\nHost: localhost\r\nAcCePt-EnCoDiNg: gzip\r\nConnection: close\r\n\r\n",
    )
    assert_true(encoded_headers.has_prefix("HTTP/1.1 200 "))
    assert_eq(
      raw_header_value(encoded_headers, "content-encoding"),
      Some("gzip"),
    )
    let last_modified = raw_header_value(encoded_headers, "last-modified").unwrap_or(
      "",
    )
    assert_eq(raw_header_value(encoded_headers, "etag"), Some("\"encoded-v1\""))
    assert_true(last_modified != "")

    let etag_headers = issue_raw_request_headers(
      port, "GET /assets/hello.txt HTTP/1.1\r\nHost: localhost\r\nAcCePt-EnCoDiNg: gzip\r\nIf-NoNe-MaTcH: \"encoded-v1\"\r\nConnection: close\r\n\r\n",
    )
    assert_true(etag_headers.has_prefix("HTTP/1.1 304 "))
    assert_eq(raw_header_value(etag_headers, "etag"), Some("\"encoded-v1\""))

    let ims_headers = issue_raw_request_headers(
      port,
      "GET /assets/hello.txt HTTP/1.1\r\nHost: localhost\r\nAcCePt-EnCoDiNg: gzip\r\nIf-MoDiFiEd-SiNcE: \{last_modified}\r\nConnection: close\r\n\r\n",
    )
    assert_true(ims_headers.has_prefix("HTTP/1.1 304 "))
    assert_eq(
      raw_header_value(ims_headers, "last-modified"),
      Some(last_modified),
    )

    let upgrade_headers = issue_raw_request_headers(
      port, "GET /ws HTTP/1.1\r\nHost: localhost\r\nCoNnEcTiOn: Upgrade\r\nUpGrAdE: websocket\r\nSeC-WeBsOcKeT-KeY: dGhlIHNhbXBsZSBub25jZQ==\r\nSeC-WeBsOcKeT-VeRsIoN: 13\r\n\r\n",
    )
    assert_true(upgrade_headers.has_prefix("HTTP/1.1 101 "))
    @async.retry(FixedDelay(20), max_retry=50, () => {
      guard log.contains("open") && log.contains("close") else {
        raise ServerNotReady
      }
    })
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve matches grouped and dynamic websocket routes" {
  let app = @crescent.App()
  app.group("/api", group => {
    group.ws("/room/:name", event => {
      match event {
        Message(peer, Text(text)) => peer.text("group:\{text}")
        _ => ()
      }
    })
  })
  with_test_server(app, port => {
    let client = @websocket.connect("ws://127.0.0.1:\{port}/api/room/alpha")
    defer client.close()

    client.send_text("joined")
    let reply = client.recv()
    debug_inspect(reply.kind, content="Text")
    inspect(reply.text.read_all(), content="group:joined")
    client.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps websocket subscriptions across events" {
  let app = @crescent.App()
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("leave")) => peer.unsubscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "fanout")
      _ => ()
    }
  })
  with_test_server(app, port => {
    let client1 = @websocket.connect("ws://127.0.0.1:\{port}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port}/hub")
    defer client2.close()

    client1.send_text("publish")
    inspect(client1.recv().text.read_all(), content="fanout")
    inspect(client2.recv().text.read_all(), content="fanout")

    client1.send_text("leave")
    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client1.recv().text.read_all()),
      content="None",
    )

    client1.send_close()
    client2.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve lets close handlers publish to remaining websocket subscribers" {
  let app = @crescent.App()
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "fanout")
      Close(peer) => peer.publish("room", "left")
      _ => ()
    }
  })
  with_test_server(app, port => {
    let client1 = @websocket.connect("ws://127.0.0.1:\{port}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port}/hub")
    defer client2.close()

    client1.send_text("publish")
    inspect(client1.recv().text.read_all(), content="fanout")
    inspect(client2.recv().text.read_all(), content="fanout")

    client1.send_close()
    match @async.with_timeout_opt(300, () => client2.recv().text.read_all()) {
      Some(message) => inspect(message, content="left")
      None => fail("timed out waiting for close handler fanout")
    }

    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="fanout")
    client2.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve isolates websocket channels per app" {
  let app1 = @crescent.App()
  let app2 = @crescent.App()
  app1.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "alpha")
      _ => ()
    }
  })
  app2.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "beta")
      _ => ()
    }
  })
  with_two_test_servers(app1, app2, (port1, port2) => {
    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("publish")
    inspect(client1.recv().text.read_all(), content="alpha")
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="beta")
    debug_inspect(
      @async.with_timeout_opt(100, () => client1.recv().text.read_all()),
      content="None",
    )

    client1.send_close()
    client2.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve isolates websocket channels per server invocation when reusing one app" {
  let app = @crescent.App()
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "fanout")
      _ => ()
    }
  })
  with_two_test_servers(app, app, (port1, port2) => {
    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("publish")
    inspect(client1.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client1.recv().text.read_all()),
      content="None",
    )

    client1.send_close()
    client2.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve isolates close-handler websocket fanout per reused app server" {
  let app = @crescent.App()
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "fanout")
      Close(peer) => peer.publish("room", "left")
      _ => ()
    }
  })
  with_two_test_servers(app, app, (port1, port2) => {
    let client1a = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1a.close()
    let client1b = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1b.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1a.send_close()
    match @async.with_timeout_opt(300, () => client1b.recv().text.read_all()) {
      Some(message) => inspect(message, content="left")
      None => fail("timed out waiting for same-server close handler fanout")
    }
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    client1b.send_text("publish")
    inspect(client1b.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client1b.recv().text.read_all()),
      content="None",
    )

    client1b.send_close()
    client2.send_close()
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve keeps other reused-app servers alive when one server is cancelled" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text("publish")) => peer.publish("room", "fanout")
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1))
    group.spawn_bg(no_wait=true, () => app.serve_on(server2))
    wait_until_ready(port1)
    wait_until_ready(port2)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("publish")
    inspect(client1.recv().text.read_all(), content="fanout")
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    task1.cancel()
    assert_eq(
      @async.with_timeout_opt(200, () => ignore(task1.wait()) catch { _ => () }),
      Some(()),
    )
    try
      @async.with_timeout_opt(300, () => client1.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected cancelled server websocket client to observe going-away close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected cancelled server websocket client to observe shutdown close, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected cancelled server websocket client to observe shutdown close, got text: \{text}",
        )
      None =>
        fail("expected cancelled server websocket client to observe shutdown")
    }

    client2.send_text("publish")
    inspect(client2.recv().text.read_all(), content="fanout")
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until sends going-away close to websocket clients on shutdown signal" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/ws", event => {
    match event {
      Message(peer, Text(text)) => peer.text(text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server = allocate_test_server()
    let port = server.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Unbounded)
    let task = group.spawn(no_wait=true, () => app.serve_on(server, shutdown~))
    wait_until_ready(port)

    let client = @websocket.connect("ws://127.0.0.1:\{port}/ws")
    defer client.close()

    client.send_text("ping")
    inspect(client.recv().text.read_all(), content="ping")

    shutdown.put(())
    try
      @async.with_timeout_opt(300, () => client.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected websocket shutdown signal to send going-away close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected websocket shutdown signal to close client, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected websocket shutdown signal to close client, got text: \{text}",
        )
      None => fail("timed out waiting for websocket shutdown close")
    }

    match @async.with_timeout_opt(300, () => task.wait()) {
      Some(_) => ()
      None => fail("timed out waiting for websocket server shutdown")
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until broadcasts going-away close when the shutdown queue is closed" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/ws", event => {
    match event {
      Message(peer, Text(text)) => peer.text(text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Unbounded)
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1, shutdown~))
    let task2 = group.spawn(no_wait=true, () => app.serve_on(server2, shutdown~))
    wait_until_ready(port1)
    wait_until_ready(port2)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/ws")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/ws")
    defer client2.close()

    client1.send_text("left")
    inspect(client1.recv().text.read_all(), content="left")
    client2.send_text("right")
    inspect(client2.recv().text.read_all(), content="right")

    shutdown.close()

    try
      @async.with_timeout_opt(300, () => client1.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected first websocket client to observe going-away close after queue close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected first websocket client to close after queue close, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected first websocket client to close after queue close, got text: \{text}",
        )
      None => fail("timed out waiting for first websocket queue-close shutdown")
    }

    try
      @async.with_timeout_opt(300, () => client2.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected second websocket client to observe going-away close after queue close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected second websocket client to close after queue close, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected second websocket client to close after queue close, got text: \{text}",
        )
      None =>
        fail("timed out waiting for second websocket queue-close shutdown")
    }

    match @async.with_timeout_opt(300, () => task1.wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for the first websocket server to stop after queue close",
        )
    }
    match @async.with_timeout_opt(300, () => task2.wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for the second websocket server to stop after queue close",
        )
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until queue close stops remaining reused websocket servers after cancellation" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text(text)) => peer.publish("room", text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Unbounded)
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1, shutdown~))
    let task2 = group.spawn(no_wait=true, () => app.serve_on(server2, shutdown~))
    wait_until_ready(port1)
    wait_until_ready(port2)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("before-cancel")
    inspect(client1.recv().text.read_all(), content="before-cancel")
    debug_inspect(
      @async.with_timeout_opt(100, () => client2.recv().text.read_all()),
      content="None",
    )

    task1.cancel()
    assert_eq(
      @async.with_timeout_opt(200, () => ignore(task1.wait()) catch { _ => () }),
      Some(()),
    )
    try
      @async.with_timeout_opt(300, () => client1.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected cancelled reused websocket client to observe going-away close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected cancelled reused websocket client to observe shutdown close, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected cancelled reused websocket client to observe shutdown close, got text: \{text}",
        )
      None =>
        fail("expected cancelled reused websocket client to observe shutdown")
    }

    client2.send_text("after-cancel")
    inspect(client2.recv().text.read_all(), content="after-cancel")

    shutdown.close()
    try
      @async.with_timeout_opt(300, () => client2.recv().text.read_all())
    catch {
      @websocket.ConnectionClosed(GoingAway, Some(reason)) =>
        inspect(reason, content="websocket server shutdown")
      @websocket.ConnectionClosed(code, reason) =>
        fail(
          "expected surviving reused websocket client to observe going-away close after queue close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      err =>
        fail(
          "expected surviving reused websocket client to close after queue close, got error: \{err}",
        )
    } noraise {
      Some(text) =>
        fail(
          "expected surviving reused websocket client to close after queue close, got text: \{text}",
        )
      None =>
        fail(
          "expected surviving reused websocket client to observe queue-close shutdown",
        )
    }

    match @async.with_timeout_opt(300, () => task2.wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for the surviving reused websocket server to stop after queue close",
        )
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until shutdown signal wakes one reused websocket server" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text(text)) => peer.publish("room", text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Blocking(0))
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1, shutdown~))
    let task2 = group.spawn(no_wait=true, () => app.serve_on(server2, shutdown~))
    wait_until_ready(port1)
    wait_until_ready(port2)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("before-signal-1")
    inspect(client1.recv().text.read_all(), content="before-signal-1")
    client2.send_text("before-signal-2")
    inspect(client2.recv().text.read_all(), content="before-signal-2")

    shutdown.put(())
    let client1_after = @async.with_timeout_opt(300, () => {
      try client1.recv().text.read_all() catch {
        err => Err(err)
      } noraise {
        text => Ok(text)
      }
    })
    let client2_after = @async.with_timeout_opt(300, () => {
      try client2.recv().text.read_all() catch {
        err => Err(err)
      } noraise {
        text => Ok(text)
      }
    })

    match client1_after {
      Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) => {
        inspect(reason, content="websocket server shutdown")
        match client2_after {
          None => ()
          Some(Err(@websocket.ConnectionClosed(code, why))) =>
            fail(
              "expected only one reused websocket client to stop after shutdown signal, but both closed: \{@debug.to_string(code)} / \{@debug.to_string(why)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected surviving reused websocket client to stay open after shutdown signal, got text: \{text}",
            )
        }
        match @async.with_timeout_opt(300, () => task1.wait()) {
          Some(_) => ()
          None =>
            fail(
              "timed out waiting for the signaled reused websocket server to stop",
            )
        }
        match @async.with_timeout_opt(100, () => task2.wait()) {
          Some(_) =>
            fail(
              "expected sibling reused websocket server to stay alive after one shutdown signal",
            )
          None => ()
        }
        client2.send_text("after-signal")
        inspect(client2.recv().text.read_all(), content="after-signal")
        try shutdown.try_put(()) catch {
          err =>
            fail(
              "expected second shutdown signal delivery to the surviving reused websocket server to succeed: \{err}",
            )
        } noraise {
          delivered =>
            if !delivered {
              fail(
                "expected surviving reused websocket server to remain blocked on the shutdown queue after one shutdown signal",
              )
            }
        }
        match
          @async.with_timeout_opt(300, () => {
            try client2.recv().text.read_all() catch {
              err => Err(err)
            } noraise {
              text => Ok(text)
            }
          }) {
          Some(Err(@websocket.ConnectionClosed(GoingAway, Some(second_reason)))) =>
            inspect(second_reason, content="websocket server shutdown")
          Some(Err(@websocket.ConnectionClosed(code, reason))) =>
            fail(
              "expected surviving reused websocket client to observe going-away close after second shutdown signal, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected surviving reused websocket client to close after second shutdown signal, got text: \{text}",
            )
          None =>
            fail(
              "expected surviving reused websocket client to observe second shutdown-signal close",
            )
        }
        match @async.with_timeout_opt(300, () => task2.wait()) {
          Some(_) => ()
          None =>
            fail(
              "timed out waiting for the surviving reused websocket server to stop after second shutdown signal",
            )
        }
      }
      Some(Err(@websocket.ConnectionClosed(code, reason))) =>
        fail(
          "expected stopped reused websocket client to observe going-away close after shutdown signal, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      Some(Err(err)) => raise err
      Some(Ok(text)) =>
        fail(
          "expected stopped reused websocket client to observe shutdown close, got text: \{text}",
        )
      None =>
        match client2_after {
          Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) => {
            inspect(reason, content="websocket server shutdown")
            match @async.with_timeout_opt(300, () => task2.wait()) {
              Some(_) => ()
              None =>
                fail(
                  "timed out waiting for the signaled reused websocket server to stop",
                )
            }
            match @async.with_timeout_opt(100, () => task1.wait()) {
              Some(_) =>
                fail(
                  "expected sibling reused websocket server to stay alive after one shutdown signal",
                )
              None => ()
            }
            client1.send_text("after-signal")
            inspect(client1.recv().text.read_all(), content="after-signal")
            try shutdown.try_put(()) catch {
              err =>
                fail(
                  "expected second shutdown signal delivery to the surviving reused websocket server to succeed: \{err}",
                )
            } noraise {
              delivered =>
                if !delivered {
                  fail(
                    "expected surviving reused websocket server to remain blocked on the shutdown queue after one shutdown signal",
                  )
                }
            }
            match
              @async.with_timeout_opt(300, () => {
                try client1.recv().text.read_all() catch {
                  err => Err(err)
                } noraise {
                  text => Ok(text)
                }
              }) {
              Some(
                Err(@websocket.ConnectionClosed(GoingAway, Some(second_reason))),
              ) => inspect(second_reason, content="websocket server shutdown")
              Some(Err(@websocket.ConnectionClosed(code, reason))) =>
                fail(
                  "expected surviving reused websocket client to observe going-away close after second shutdown signal, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
                )
              Some(Err(err)) => raise err
              Some(Ok(text)) =>
                fail(
                  "expected surviving reused websocket client to close after second shutdown signal, got text: \{text}",
                )
              None =>
                fail(
                  "expected surviving reused websocket client to observe second shutdown-signal close",
                )
            }
            match @async.with_timeout_opt(300, () => task1.wait()) {
              Some(_) => ()
              None =>
                fail(
                  "timed out waiting for the surviving reused websocket server to stop after second shutdown signal",
                )
            }
          }
          Some(Err(@websocket.ConnectionClosed(code, reason))) =>
            fail(
              "expected exactly one reused websocket client to stop after shutdown signal, but got unexpected second close: \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected a reused websocket client to stop after shutdown signal, got text: \{text}",
            )
          None =>
            fail(
              "expected exactly one reused websocket client to stop after shutdown signal",
            )
        }
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until queue close stops surviving reused websocket server after shutdown signal" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text(text)) => peer.publish("room", text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Blocking(0))
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1, shutdown~))
    let task2 = group.spawn(no_wait=true, () => app.serve_on(server2, shutdown~))
    wait_until_ready(port1)
    wait_until_ready(port2)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()

    client1.send_text("before-signal-1")
    inspect(client1.recv().text.read_all(), content="before-signal-1")
    client2.send_text("before-signal-2")
    inspect(client2.recv().text.read_all(), content="before-signal-2")

    shutdown.put(())
    let client1_after = @async.with_timeout_opt(300, () => {
      try client1.recv().text.read_all() catch {
        err => Err(err)
      } noraise {
        text => Ok(text)
      }
    })
    let client2_after = @async.with_timeout_opt(300, () => {
      try client2.recv().text.read_all() catch {
        err => Err(err)
      } noraise {
        text => Ok(text)
      }
    })

    match client1_after {
      Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) => {
        inspect(reason, content="websocket server shutdown")
        match client2_after {
          None => ()
          Some(Err(@websocket.ConnectionClosed(code, why))) =>
            fail(
              "expected only one reused websocket client to stop after shutdown signal, but both closed: \{@debug.to_string(code)} / \{@debug.to_string(why)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected surviving reused websocket client to stay open after shutdown signal, got text: \{text}",
            )
        }
        match @async.with_timeout_opt(300, () => task1.wait()) {
          Some(_) => ()
          None =>
            fail(
              "timed out waiting for the signaled reused websocket server to stop",
            )
        }
        match @async.with_timeout_opt(100, () => task2.wait()) {
          Some(_) =>
            fail(
              "expected sibling reused websocket server to stay alive after one shutdown signal",
            )
          None => ()
        }
        client2.send_text("after-signal")
        inspect(client2.recv().text.read_all(), content="after-signal")
        shutdown.close()
        match
          @async.with_timeout_opt(300, () => {
            try client2.recv().text.read_all() catch {
              err => Err(err)
            } noraise {
              text => Ok(text)
            }
          }) {
          Some(Err(@websocket.ConnectionClosed(GoingAway, Some(close_reason)))) =>
            inspect(close_reason, content="websocket server shutdown")
          Some(Err(@websocket.ConnectionClosed(code, reason))) =>
            fail(
              "expected surviving reused websocket client to observe going-away close after queue close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected surviving reused websocket client to close after queue close, got text: \{text}",
            )
          None =>
            fail(
              "expected surviving reused websocket client to observe queue-close shutdown after shutdown signal",
            )
        }
        match @async.with_timeout_opt(300, () => task2.wait()) {
          Some(_) => ()
          None =>
            fail(
              "timed out waiting for the surviving reused websocket server to stop after queue close",
            )
        }
      }
      Some(Err(@websocket.ConnectionClosed(code, reason))) =>
        fail(
          "expected stopped reused websocket client to observe going-away close after shutdown signal, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
        )
      Some(Err(err)) => raise err
      Some(Ok(text)) =>
        fail(
          "expected stopped reused websocket client to observe shutdown close, got text: \{text}",
        )
      None =>
        match client2_after {
          Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) => {
            inspect(reason, content="websocket server shutdown")
            match @async.with_timeout_opt(300, () => task2.wait()) {
              Some(_) => ()
              None =>
                fail(
                  "timed out waiting for the signaled reused websocket server to stop",
                )
            }
            match @async.with_timeout_opt(100, () => task1.wait()) {
              Some(_) =>
                fail(
                  "expected sibling reused websocket server to stay alive after one shutdown signal",
                )
              None => ()
            }
            client1.send_text("after-signal")
            inspect(client1.recv().text.read_all(), content="after-signal")
            shutdown.close()
            match
              @async.with_timeout_opt(300, () => {
                try client1.recv().text.read_all() catch {
                  err => Err(err)
                } noraise {
                  text => Ok(text)
                }
              }) {
              Some(
                Err(@websocket.ConnectionClosed(GoingAway, Some(close_reason))),
              ) => inspect(close_reason, content="websocket server shutdown")
              Some(Err(@websocket.ConnectionClosed(code, reason))) =>
                fail(
                  "expected surviving reused websocket client to observe going-away close after queue close, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
                )
              Some(Err(err)) => raise err
              Some(Ok(text)) =>
                fail(
                  "expected surviving reused websocket client to close after queue close, got text: \{text}",
                )
              None =>
                fail(
                  "expected surviving reused websocket client to observe queue-close shutdown after shutdown signal",
                )
            }
            match @async.with_timeout_opt(300, () => task1.wait()) {
              Some(_) => ()
              None =>
                fail(
                  "timed out waiting for the surviving reused websocket server to stop after queue close",
                )
            }
          }
          Some(Err(@websocket.ConnectionClosed(code, reason))) =>
            fail(
              "expected exactly one reused websocket client to stop after shutdown signal, but got unexpected second close: \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected a reused websocket client to stop after shutdown signal, got text: \{text}",
            )
          None =>
            fail(
              "expected exactly one reused websocket client to stop after shutdown signal",
            )
        }
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}

///|
async test "serve_on_until queue close broadcasts to remaining reused websocket servers after shutdown signal" {
  let app = @crescent.App()
  app.get("/__app_ready", _ => "ready")
  app.ws("/hub", event => {
    match event {
      Open(peer) => peer.subscribe("room")
      Message(peer, Text(text)) => peer.publish("room", text)
      _ => ()
    }
  })
  @async.with_task_group(group => {
    let server1 = allocate_test_server()
    let server2 = allocate_test_server()
    let server3 = allocate_test_server()
    let port1 = server1.local_addr().port.to_int()
    let port2 = server2.local_addr().port.to_int()
    let port3 = server3.local_addr().port.to_int()
    let shutdown = @async.Queue(kind=Blocking(0))
    let task1 = group.spawn(no_wait=true, () => app.serve_on(server1, shutdown~))
    let task2 = group.spawn(no_wait=true, () => app.serve_on(server2, shutdown~))
    let task3 = group.spawn(no_wait=true, () => app.serve_on(server3, shutdown~))
    wait_until_ready(port1)
    wait_until_ready(port2)
    wait_until_ready(port3)

    let client1 = @websocket.connect("ws://127.0.0.1:\{port1}/hub")
    defer client1.close()
    let client2 = @websocket.connect("ws://127.0.0.1:\{port2}/hub")
    defer client2.close()
    let client3 = @websocket.connect("ws://127.0.0.1:\{port3}/hub")
    defer client3.close()
    let clients = [client1, client2, client3]
    let tasks = [task1, task2, task3]

    fn classify_shutdown_signal_results(
      outcomes : Array[Result[String, Error]?],
    ) -> Int32 raise {
      let mut stopped_index = -1
      for i = 0; i < outcomes.length(); i = i + 1 {
        match outcomes[i] {
          None => ()
          Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) => {
            if stopped_index >= 0 {
              fail(
                "expected exactly one reused websocket client to stop after shutdown signal, but client \{stopped_index + 1} and client \{i + 1} both closed",
              )
            }
            inspect(reason, content="websocket server shutdown")
            stopped_index = i
          }
          Some(Err(@websocket.ConnectionClosed(code, reason))) =>
            fail(
              "expected client \{i + 1} to stay open or observe a going-away close after shutdown signal, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
            )
          Some(Err(err)) => raise err
          Some(Ok(text)) =>
            fail(
              "expected client \{i + 1} to stay open or observe a shutdown close after shutdown signal, got text: \{text}",
            )
        }
      }
      if stopped_index < 0 {
        fail(
          "expected exactly one reused websocket client to stop after shutdown signal",
        )
      }
      stopped_index
    }

    fn expect_shutdown_close(
      outcome : Result[String, Error]?,
      client_index : Int32,
      phase : String,
    ) -> Unit raise {
      match outcome {
        Some(Err(@websocket.ConnectionClosed(GoingAway, Some(reason)))) =>
          inspect(reason, content="websocket server shutdown")
        Some(Err(@websocket.ConnectionClosed(code, reason))) =>
          fail(
            "expected client \{client_index + 1} to observe going-away close during \{phase}, got \{@debug.to_string(code)} / \{@debug.to_string(reason)}",
          )
        Some(Err(err)) => raise err
        Some(Ok(text)) =>
          fail(
            "expected client \{client_index + 1} to close during \{phase}, got text: \{text}",
          )
        None =>
          fail(
            "expected client \{client_index + 1} to observe shutdown during \{phase}",
          )
      }
    }

    for i = 0; i < clients.length(); i = i + 1 {
      let text = "before-signal-\{i + 1}"
      clients[i].send_text(text)
      inspect(clients[i].recv().text.read_all(), content=text)
    }

    shutdown.put(())
    let outcomes = [
      @async.with_timeout_opt(300, () => {
        try client1.recv().text.read_all() catch {
          err => Err(err)
        } noraise {
          text => Ok(text)
        }
      }),
      @async.with_timeout_opt(300, () => {
        try client2.recv().text.read_all() catch {
          err => Err(err)
        } noraise {
          text => Ok(text)
        }
      }),
      @async.with_timeout_opt(300, () => {
        try client3.recv().text.read_all() catch {
          err => Err(err)
        } noraise {
          text => Ok(text)
        }
      }),
    ]
    let stopped_index = classify_shutdown_signal_results(outcomes)

    let surviving_indexes : Array[Int32] = []
    for i = 0; i < clients.length(); i = i + 1 {
      if i != stopped_index {
        surviving_indexes.push(i)
      }
    }

    match @async.with_timeout_opt(300, () => tasks[stopped_index].wait()) {
      Some(_) => ()
      None =>
        fail(
          "timed out waiting for reused websocket server \{stopped_index + 1} to stop after shutdown signal",
        )
    }

    for surviving_index in surviving_indexes {
      match @async.with_timeout_opt(100, () => tasks[surviving_index].wait()) {
        Some(_) =>
          fail(
            "expected reused websocket server \{surviving_index + 1} to stay alive after one shutdown signal",
          )
        None => ()
      }
    }

    for surviving_index in surviving_indexes {
      let text = "after-signal-\{surviving_index + 1}"
      clients[surviving_index].send_text(text)
      inspect(clients[surviving_index].recv().text.read_all(), content=text)
    }

    for surviving_index in surviving_indexes {
      match @async.with_timeout_opt(100, () => tasks[surviving_index].wait()) {
        Some(_) =>
          fail(
            "expected reused websocket server \{surviving_index + 1} to remain alive immediately before queue close",
          )
        None => ()
      }
    }

    shutdown.close()

    for surviving_index in surviving_indexes {
      expect_shutdown_close(
        @async.with_timeout_opt(300, () => {
          try clients[surviving_index].recv().text.read_all() catch {
            err => Err(err)
          } noraise {
            text => Ok(text)
          }
        }),
        surviving_index,
        "queue close after shutdown signal",
      )
    }

    for surviving_index in surviving_indexes {
      match @async.with_timeout_opt(300, () => tasks[surviving_index].wait()) {
        Some(_) => ()
        None =>
          fail(
            "timed out waiting for reused websocket server \{surviving_index + 1} to stop after queue close",
          )
      }
    }
  }) catch {
    SocketBindUnavailable => return
    err => raise err
  }
}
