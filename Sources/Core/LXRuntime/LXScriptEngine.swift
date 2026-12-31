import Foundation
import JavaScriptCore

enum LXEngineError: LocalizedError {
  case scriptNotLoaded
  case initializationTimeout
  case initializationFailed(String)
  case scriptException(String)
  case invalidURLResponse(String)
  case unsupportedAction

  var errorDescription: String? {
    switch self {
    case .scriptNotLoaded: return "尚未加载可用的落雪音源脚本"
    case .initializationTimeout: return "音源脚本初始化超时（未触发 inited 事件）"
    case .initializationFailed(let msg): return "音源初始化失败：\(msg)"
    case .scriptException(let msg): return "音源脚本异常：\(msg)"
    case .invalidURLResponse(let msg): return "音源未返回有效播放链接：\(msg)"
    case .unsupportedAction: return "当前音源不支持该操作"
    }
  }
}

/// Thread-safe JavaScriptCore sandbox compatible with LX Music v1 / v2 custom source scripts.
final class LXScriptEngine: @unchecked Sendable {
  private let jsQueue = DispatchQueue(label: "com.huanggd.imusic.lxjs", qos: .userInitiated)
  private var vm: JSVirtualMachine?
  private var context: JSContext?

  private var timers: [Int: DispatchWorkItem] = [:]
  private var nextTimerId = 1

  private var pendingTasks: [String: URLSessionDataTask] = [:]
  private var nextTaskId = 1

  private var initContinuation: CheckedContinuation<[String: [String]], Error>?
  private var pendingRequests: [String: CheckedContinuation<Any?, Error>] = [:]
  private var nextRequestId = 1

  var onLog: (@Sendable (LXLogEntry.Level, String) -> Void)?

  private func emitLog(_ level: LXLogEntry.Level, _ message: String) {
    onLog?(level, message)
  }

  func reset() {
    jsQueue.sync {
      self.cleanupLocked()
    }
  }

  private func cleanupLocked() {
    timers.values.forEach { $0.cancel() }
    timers.removeAll()
    pendingTasks.values.forEach { $0.cancel() }
    pendingTasks.removeAll()

    if let cont = initContinuation {
      initContinuation = nil
      cont.resume(throwing: LXEngineError.initializationFailed("引擎已重置"))
    }
    let reqs = pendingRequests
    pendingRequests.removeAll()
    for (_, cont) in reqs {
      cont.resume(throwing: LXEngineError.scriptNotLoaded)
    }

    context = nil
    vm = nil
  }

  /// Load and initialize a custom LX Music JS source script.
  func load(script: LXSourceScript) async throws -> [String: [String]] {
    return try await withCheckedThrowingContinuation { continuation in
      jsQueue.async { [weak self] in
        guard let self = self else {
          continuation.resume(throwing: LXEngineError.scriptNotLoaded)
          return
        }
        self.cleanupLocked()

        let vm = JSVirtualMachine()
        guard let ctx = JSContext(virtualMachine: vm) else {
          continuation.resume(throwing: LXEngineError.initializationFailed("无法创建 JSContext"))
          return
        }
        self.vm = vm
        self.context = ctx
        self.initContinuation = continuation

        ctx.exceptionHandler = { [weak self] _, exception in
          let msg = exception?.toString() ?? "Unknown JS Error"
          self?.emitLog(.error, "JS Exception: \(msg)")
          if let cont = self?.initContinuation {
            self?.initContinuation = nil
            cont.resume(throwing: LXEngineError.scriptException(msg))
          }
        }

        self.installNativeBridges(into: ctx)
        self.installLXBootstrap(into: ctx, script: script)

        self.emitLog(.info, "正在执行落雪音源脚本：\(script.name) v\(script.version)")
        ctx.evaluateScript(script.rawScript)

        // Timeout guard in case script never calls send(EVENT_NAMES.inited, ...)
        let timeoutItem = DispatchWorkItem { [weak self] in
          guard let self = self, let cont = self.initContinuation else { return }
          self.initContinuation = nil
          self.emitLog(.error, "脚本 12 秒内未发出 EVENT_NAMES.inited 事件")
          cont.resume(throwing: LXEngineError.initializationTimeout)
        }
        self.jsQueue.asyncAfter(deadline: .now() + 12, execute: timeoutItem)
      }
    }
  }

  /// Ask active LX script for a playable audio URL (`action: "musicUrl"`).
  func resolveMusicURL(song: Song, quality: AudioQuality) async throws -> URL {
    let info: [String: Any] = [
      "type": quality.rawValue,
      "musicInfo": song.toLXMusicInfo()
    ]
    let result = try await dispatchLXRequest(source: song.platform.rawValue, action: "musicUrl", info: info)
    if let urlStr = result as? String, let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)),
       url.scheme == "http" || url.scheme == "https" {
      return url
    }
    if let dict = result as? [String: Any],
       let urlStr = (dict["url"] as? String) ?? (dict["data"] as? String),
       let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)) {
      return url
    }
    throw LXEngineError.invalidURLResponse(String(describing: result ?? "nil"))
  }

  /// Fallback lyric resolver (`action: "lyric"`).
  func resolveLyric(song: Song) async throws -> (lyric: String, tlyric: String?) {
    let info: [String: Any] = ["musicInfo": song.toLXMusicInfo()]
    let result = try await dispatchLXRequest(source: song.platform.rawValue, action: "lyric", info: info)
    if let dict = result as? [String: Any] {
      let lrc = (dict["lyric"] as? String) ?? ""
      let tlyric = dict["tlyric"] as? String
      return (lrc, tlyric)
    }
    if let str = result as? String {
      return (str, nil)
    }
    throw LXEngineError.unsupportedAction
  }

  /// Fallback cover image resolver (`action: "pic"`).
  func resolvePic(song: Song) async throws -> String? {
    let info: [String: Any] = ["musicInfo": song.toLXMusicInfo()]
    let result = try await dispatchLXRequest(source: song.platform.rawValue, action: "pic", info: info)
    if let str = result as? String, str.hasPrefix("http") {
      return str
    }
    return nil
  }

  private func dispatchLXRequest(source: String, action: String, info: [String: Any]) async throws -> Any? {
    return try await withCheckedThrowingContinuation { continuation in
      jsQueue.async { [weak self] in
        guard let self = self, let ctx = self.context else {
          continuation.resume(throwing: LXEngineError.scriptNotLoaded)
          return
        }
        let reqId = "req_\(self.nextRequestId)"
        self.nextRequestId += 1
        self.pendingRequests[reqId] = continuation

        let payload: [String: Any] = [
          "source": source,
          "action": action,
          "info": info
        ]

        if let invoke = ctx.objectForKeyedSubscript("__lxInvokeRequest"), !invoke.isUndefined {
          invoke.call(withArguments: [reqId, payload])
        } else {
          self.pendingRequests.removeValue(forKey: reqId)
          continuation.resume(throwing: LXEngineError.scriptNotLoaded)
          return
        }

        // 15s request timeout guard
        self.jsQueue.asyncAfter(deadline: .now() + 15) { [weak self] in
          guard let self = self, let cont = self.pendingRequests.removeValue(forKey: reqId) else { return }
          self.emitLog(.warn, "请求超时: \(source) / \(action)")
          cont.resume(throwing: LXEngineError.invalidURLResponse("音源响应超时"))
        }
      }
    }
  }

  // MARK: - Native Bridges

  private func installNativeBridges(into ctx: JSContext) {
    // 1. Logging
    let logFn: @convention(block) (String, String) -> Void = { [weak self] levelStr, msg in
      let level: LXLogEntry.Level
      switch levelStr {
      case "error": level = .error
      case "warn": level = .warn
      case "ok": level = .success
      default: level = .info
      }
      self?.emitLog(level, msg)
    }
    ctx.setObject(logFn, forKeyedSubscript: "__nativeLog" as NSString)

    // 2. Timers (setTimeout / clearTimeout)
    let setTimeoutFn: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, delayMs in
      guard let self = self else { return 0 }
      let id = self.nextTimerId
      self.nextTimerId += 1
      let work = DispatchWorkItem { [weak self] in
        guard let self = self else { return }
        self.timers.removeValue(forKey: id)
        callback.call(withArguments: [])
      }
      self.timers[id] = work
      let delay = max(0, delayMs) / 1000.0
      self.jsQueue.asyncAfter(deadline: .now() + delay, execute: work)
      return id
    }
    ctx.setObject(setTimeoutFn, forKeyedSubscript: "__nativeSetTimeout" as NSString)

    let clearTimeoutFn: @convention(block) (Int) -> Void = { [weak self] id in
      self?.timers[id]?.cancel()
      self?.timers.removeValue(forKey: id)
    }
    ctx.setObject(clearTimeoutFn, forKeyedSubscript: "__nativeClearTimeout" as NSString)

    // 3. Base64 / Encoding / Crypto / Zlib
    let md5Fn: @convention(block) (String) -> String = { input in
      LXCryptoUtils.md5Hex(input)
    }
    ctx.setObject(md5Fn, forKeyedSubscript: "__nativeMD5" as NSString)

    let randomBytesFn: @convention(block) (Int) -> String = { size in
      LXCryptoUtils.randomBytes(size).base64EncodedString()
    }
    ctx.setObject(randomBytesFn, forKeyedSubscript: "__nativeRandomBytesB64" as NSString)

    let strToB64Fn: @convention(block) (String, String) -> String = { str, enc in
      LXCryptoUtils.decodeString(str, encoding: enc).base64EncodedString()
    }
    ctx.setObject(strToB64Fn, forKeyedSubscript: "__nativeStrToB64" as NSString)

    let b64ToStrFn: @convention(block) (String, String) -> String = { b64, enc in
      let data = Data(base64Encoded: b64) ?? Data()
      return LXCryptoUtils.encodeData(data, encoding: enc)
    }
    ctx.setObject(b64ToStrFn, forKeyedSubscript: "__nativeB64ToStr" as NSString)

    let aesEncryptFn: @convention(block) (String, String, String, String) -> String = { dataB64, mode, keyB64, ivB64 in
      let d = Data(base64Encoded: dataB64) ?? Data()
      let k = Data(base64Encoded: keyB64) ?? Data()
      let iv = Data(base64Encoded: ivB64) ?? Data()
      let encrypted = LXCryptoUtils.aesEncrypt(data: d, mode: mode, key: k, iv: iv) ?? Data()
      return encrypted.base64EncodedString()
    }
    ctx.setObject(aesEncryptFn, forKeyedSubscript: "__nativeAESEncryptB64" as NSString)

    let inflateFn: @convention(block) (String) -> String = { b64 in
      let d = Data(base64Encoded: b64) ?? Data()
      return (LXCryptoUtils.zlibInflate(d) ?? Data()).base64EncodedString()
    }
    ctx.setObject(inflateFn, forKeyedSubscript: "__nativeInflateB64" as NSString)

    let deflateFn: @convention(block) (String) -> String = { b64 in
      let d = Data(base64Encoded: b64) ?? Data()
      return (LXCryptoUtils.zlibDeflate(d) ?? Data()).base64EncodedString()
    }
    ctx.setObject(deflateFn, forKeyedSubscript: "__nativeDeflateB64" as NSString)

    // 4. Native HTTP bridge for lx.request
    let httpFn: @convention(block) (String, JSValue, JSValue) -> String = { [weak self] urlString, optionsVal, callback in
      guard let self = self else { return "" }
      let taskId = "http_\(self.nextTaskId)"
      self.nextTaskId += 1

      guard let url = URL(string: urlString) else {
        callback.call(withArguments: ["Invalid URL: \(urlString)", NSNull(), NSNull()])
        return taskId
      }

      var req = URLRequest(url: url)
      let opts = optionsVal.toDictionary() ?? [:]
      let method = ((opts["method"] as? String) ?? "GET").uppercased()
      req.httpMethod = method

      let timeoutMs = (opts["timeout"] as? Double) ?? 15_000
      req.timeoutInterval = max(3, min(timeoutMs / 1000.0, 45))

      if let headers = opts["headers"] as? [String: Any] {
        for (k, v) in headers {
          req.setValue(String(describing: v), forHTTPHeaderField: k)
        }
      }
      if req.value(forHTTPHeaderField: "User-Agent") == nil {
        req.setValue("lx-music-request/2.0.0", forHTTPHeaderField: "User-Agent")
      }

      if let body = opts["body"] {
        if let str = body as? String {
          req.httpBody = Data(str.utf8)
        } else if JSONSerialization.isValidJSONObject(body),
                  let json = try? JSONSerialization.data(withJSONObject: body) {
          req.httpBody = json
          if req.value(forHTTPHeaderField: "Content-Type") == nil {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
          }
        }
      } else if let form = opts["form"] as? [String: Any] {
        let encoded = form.map { k, v in
          let ek = k.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? k
          let ev = String(describing: v).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
          return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = Data(encoded.utf8)
        if req.value(forHTTPHeaderField: "Content-Type") == nil {
          req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
      }

      let task = URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
        guard let self = self else { return }
        self.jsQueue.async {
          self.pendingTasks.removeValue(forKey: taskId)
          if let error = error {
            callback.call(withArguments: [error.localizedDescription, NSNull(), NSNull()])
            return
          }
          let httpResp = response as? HTTPURLResponse
          let statusCode = httpResp?.statusCode ?? 200
          var respHeaders: [String: String] = [:]
          if let all = httpResp?.allHeaderFields {
            for (k, v) in all {
              respHeaders[String(describing: k).lowercased()] = String(describing: v)
            }
          }
          let rawStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
          var parsedBody: Any = rawStr
          if let d = data,
             let json = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) {
            parsedBody = json
          }

          let respDict: [String: Any] = [
            "statusCode": statusCode,
            "statusMessage": HTTPURLResponse.localizedString(forStatusCode: statusCode),
            "headers": respHeaders,
            "body": parsedBody,
            "raw": rawStr
          ]
          callback.call(withArguments: [NSNull(), respDict, parsedBody])
        }
      }
      self.pendingTasks[taskId] = task
      task.resume()
      return taskId
    }
    ctx.setObject(httpFn, forKeyedSubscript: "__nativeHTTP" as NSString)

    let cancelHttpFn: @convention(block) (String) -> Void = { [weak self] taskId in
      self?.pendingTasks[taskId]?.cancel()
      self?.pendingTasks.removeValue(forKey: taskId)
    }
    ctx.setObject(cancelHttpFn, forKeyedSubscript: "__nativeCancelHTTP" as NSString)

    // 5. LX Event callbacks back to Swift
    let onInitedFn: @convention(block) (JSValue) -> Void = { [weak self] dataVal in
      guard let self = self else { return }
      let dict = dataVal.toDictionary() ?? [:]
      let status = (dict["status"] as? Bool) ?? true
      if !status {
        let msg = (dict["message"] as? String) ?? "脚本返回 status = false"
        self.emitLog(.error, "音源初始化被拒绝：\(msg)")
        if let cont = self.initContinuation {
          self.initContinuation = nil
          cont.resume(throwing: LXEngineError.initializationFailed(msg))
        }
        return
      }

      var supported: [String: [String]] = [:]
      if let sources = dict["sources"] as? [String: Any] {
        for (platformKey, value) in sources {
          if let info = value as? [String: Any] {
            if let qualitys = info["qualitys"] as? [String] {
              supported[platformKey] = qualitys
            } else if let qualityDict = info["qualitys"] as? [String: Any] {
              supported[platformKey] = Array(qualityDict.keys)
            } else {
              // Some v1 scripts pass { '128k': '128', '320k': '320' } directly
              let directKeys = info.keys.filter { ["128k", "320k", "flac", "flac24bit"].contains($0) }
              supported[platformKey] = directKeys.isEmpty ? ["128k", "320k", "flac"] : Array(directKeys)
            }
          }
        }
      }

      self.emitLog(.success, "EVENT_NAMES.inited → 支持平台：\(supported.keys.sorted().joined(separator: ", "))")
      if let cont = self.initContinuation {
        self.initContinuation = nil
        cont.resume(returning: supported)
      }
    }
    ctx.setObject(onInitedFn, forKeyedSubscript: "__nativeOnInited" as NSString)

    let onResolveFn: @convention(block) (String, JSValue) -> Void = { [weak self] reqId, val in
      guard let self = self, let cont = self.pendingRequests.removeValue(forKey: reqId) else { return }
      cont.resume(returning: val.toObject())
    }
    ctx.setObject(onResolveFn, forKeyedSubscript: "__nativeOnRequestResolve" as NSString)

    let onRejectFn: @convention(block) (String, String) -> Void = { [weak self] reqId, errMsg in
      guard let self = self, let cont = self.pendingRequests.removeValue(forKey: reqId) else { return }
      self.emitLog(.warn, "音源请求失败：\(errMsg)")
      cont.resume(throwing: LXEngineError.invalidURLResponse(errMsg))
    }
    ctx.setObject(onRejectFn, forKeyedSubscript: "__nativeOnRequestReject" as NSString)
  }

  private func installLXBootstrap(into ctx: JSContext, script: LXSourceScript) {
    let scriptInfo: [String: Any] = [
      "name": script.name,
      "description": script.description,
      "version": script.version,
      "author": script.author,
      "homepage": script.homepage,
      "rawScript": script.rawScript
    ]
    ctx.setObject(scriptInfo, forKeyedSubscript: "__lxCurrentScriptInfo" as NSString)

    let bootstrapJS = """
    (function() {
      var g = typeof globalThis !== 'undefined' ? globalThis : this;
      g.global = g;
      g.window = g;

      g.console = {
        log: function() { __nativeLog('info', Array.prototype.slice.call(arguments).map(String).join(' ')); },
        info: function() { __nativeLog('info', Array.prototype.slice.call(arguments).map(String).join(' ')); },
        warn: function() { __nativeLog('warn', Array.prototype.slice.call(arguments).map(String).join(' ')); },
        error: function() { __nativeLog('error', Array.prototype.slice.call(arguments).map(String).join(' ')); }
      };

      g.setTimeout = function(fn, ms) {
        var args = Array.prototype.slice.call(arguments, 2);
        return __nativeSetTimeout(function() { fn.apply(null, args); }, ms || 0);
      };
      g.clearTimeout = function(id) { __nativeClearTimeout(id || 0); };
      g.setInterval = function(fn, ms) { return g.setTimeout(fn, ms); };
      g.clearInterval = function(id) { __nativeClearTimeout(id || 0); };

      g.btoa = function(str) { return __nativeStrToB64(String(str), 'latin1'); };
      g.atob = function(b64) { return __nativeB64ToStr(String(b64), 'latin1'); };

      function LXBuffer(b64) {
        this.__b64 = b64 || '';
      }
      LXBuffer.prototype.toString = function(enc) {
        return __nativeB64ToStr(this.__b64, enc || 'utf8');
      };
      function toB64(val, enc) {
        if (val instanceof LXBuffer) return val.__b64;
        if (val && typeof val === 'object' && typeof val.__b64 === 'string') return val.__b64;
        if (Array.isArray(val)) {
          var s = '';
          for (var i = 0; i < val.length; i++) s += String.fromCharCode(val[i] & 255);
          return __nativeStrToB64(s, 'latin1');
        }
        return __nativeStrToB64(String(val == null ? '' : val), enc || 'utf8');
      }

      var EVENT_NAMES = {
        inited: 'inited',
        request: 'request',
        updateAlert: 'updateAlert'
      };
      var handlers = {};

      g.lx = {
        EVENT_NAMES: EVENT_NAMES,
        version: '2.0.0',
        env: 'mobile',
        currentScriptInfo: __lxCurrentScriptInfo,
        on: function(eventName, handler) {
          handlers[eventName] = handler;
        },
        send: function(eventName, data) {
          if (eventName === EVENT_NAMES.inited) {
            __nativeOnInited(data || {});
          } else if (eventName === EVENT_NAMES.updateAlert) {
            __nativeLog('info', '音源提示更新: ' + (data && data.log ? data.log : ''));
          }
          return Promise.resolve();
        },
        request: function(url, options, callback) {
          var opts = options;
          var cb = callback;
          if (typeof options === 'function') {
            cb = options;
            opts = {};
          }
          opts = opts || {};
          var taskId = __nativeHTTP(String(url), opts, function(errStr, resp, body) {
            if (typeof cb !== 'function') return;
            if (errStr) {
              cb(new Error(String(errStr)), null, null);
            } else {
              cb(null, resp, body);
            }
          });
          return function cancelHttp() {
            __nativeCancelHTTP(taskId);
          };
        },
        utils: {
          buffer: {
            from: function(data, encoding) {
              return new LXBuffer(toB64(data, encoding || 'utf8'));
            },
            bufToString: function(buf, encoding) {
              return __nativeB64ToStr(toB64(buf, 'utf8'), encoding || 'utf8');
            }
          },
          crypto: {
            md5: function(str) {
              return __nativeMD5(String(str == null ? '' : str));
            },
            randomBytes: function(size) {
              return new LXBuffer(__nativeRandomBytesB64(size || 16));
            },
            aesEncrypt: function(buffer, mode, key, iv) {
              var outB64 = __nativeAESEncryptB64(
                toB64(buffer, 'utf8'),
                String(mode || 'aes-128-cbc'),
                toB64(key, 'utf8'),
                toB64(iv || '', 'utf8')
              );
              return new LXBuffer(outB64);
            }
          },
          zlib: {
            inflate: function(buf) {
              return Promise.resolve(new LXBuffer(__nativeInflateB64(toB64(buf, 'utf8'))));
            },
            deflate: function(buf) {
              return Promise.resolve(new LXBuffer(__nativeDeflateB64(toB64(buf, 'utf8'))));
            }
          }
        }
      };

      g.__lxInvokeRequest = function(reqId, payload) {
        var handler = handlers[EVENT_NAMES.request];
        if (typeof handler !== 'function') {
          __nativeOnRequestReject(reqId, '音源脚本未注册 request 事件监听');
          return;
        }
        try {
          var ret = handler(payload);
          Promise.resolve(ret).then(function(val) {
            __nativeOnRequestResolve(reqId, val);
          }, function(err) {
            __nativeOnRequestReject(reqId, err && err.message ? err.message : String(err));
          });
        } catch (e) {
          __nativeOnRequestReject(reqId, e && e.message ? e.message : String(e));
        }
      };
    })();
    """
    ctx.evaluateScript(bootstrapJS)
  }
}
