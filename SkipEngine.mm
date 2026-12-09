//
//  SkipEngine.mm
//  CourseSkip v2.5 —— 视频按会话时长；文档按 token 时间字段伪造 + 限流退避
//

#import "SkipEngine.h"

// 注入到 web-view 课件里的脚本（等价于 inject.js，构建时不再需要代码生成）
static const char *kCTSInjectJS = R"JS(
(function () {
  if (window.__cts_loaded__) return;
  window.__cts_loaded__ = true;
  var TARGET = 7200;
  var DUR = /(duration|study_?time|learn(ed)?_?time|watch_?time|play_?time|listen_?time|elapsed|seconds|secs|时长)/i;
  var BAD = /(timestamp|create_?time|update_?time|start_?time|end_?time|expire|nonce|sign|token|date)/i;
  var PCT = /(progress|percent|completion|finish_?rate|完成率|进度)/i;

  function fix(k, v, obj) {
    if (BAD.test(k)) return v;
    if (PCT.test(k) && typeof v === 'number') return v > 1.0001 ? 100 : 1;
    if (DUR.test(k) && typeof v === 'number') return v >= TARGET ? v : TARGET;
    return v;
  }
  function walk(o, d) {
    if (d > 20 || !o || typeof o !== 'object') return o;
    if (Array.isArray(o)) { for (var i = 0; i < o.length; i++) o[i] = walk(o[i], d + 1); return o; }
    for (var k in o) if (Object.prototype.hasOwnProperty.call(o, k)) o[k] = fix(k, walk(o[k], d + 1), o);
    return o;
  }
  function body(b) {
    if (typeof b === 'string') {
      var t = b.trim();
      if (t[0] === '{' || t[0] === '[') { try { return JSON.stringify(walk(JSON.parse(t), 0)); } catch (e) { return b; } }
      if (t.indexOf('=') > 0 && t.indexOf('{') < 0) {
        var p = t.split('&'), ch = false;
        for (var i = 0; i < p.length; i++) {
          var e = p[i].indexOf('='); if (e < 0) continue;
          var k = decodeURIComponent(p[i].substr(0, e)), v = decodeURIComponent(p[i].substr(e + 1));
          var f = fix(k, v, null);
          if (f !== v) { ch = true; p[i] = p[i].substr(0, e) + '=' + encodeURIComponent(f); }
        }
        return ch ? p.join('&') : b;
      }
      return b;
    }
    if (b && typeof b === 'object') { try { walk(b, 0); } catch (e) {} }
    return b;
  }
  var send = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.send = function (d) { return send.call(this, body(d)); };
  if (window.fetch) {
    var f = window.fetch;
    window.fetch = function (i, init) {
      try {
        if (init && init.body != null) init.body = body(init.body);
        else if (i && typeof i === 'object' && i.body != null) i.body = body(i.body);
      } catch (e) {}
      return f.apply(this, arguments);
    };
  }
  var parse = JSON.parse;
  JSON.parse = function (t, r) { var o = parse.call(this, t, r); try { walk(o, 0); } catch (e) {} return o; };

  function blast(v) {
    try {
      if (v.playbackRate < 16) v.playbackRate = 16;
      if (isFinite(v.duration) && v.duration > 0) {
        v.muted = true;
        v.currentTime = Math.max(0, v.duration - 0.2);
        v.dispatchEvent(new Event('timeupdate', { bubbles: true }));
        v.dispatchEvent(new Event('ended'));
      }
    } catch (e) {}
  }
  setInterval(function () {
    var vs = document.getElementsByTagName('video');
    for (var i = 0; i < vs.length; i++) blast(vs[i]);
  }, 1500);
})();
)JS";

#define CTSLog(...) NSLog(@"[CourseSkip] " __VA_ARGS__)

static BOOL CTSIsLearningType(NSString *type) {
    if (![type isKindOfClass:NSString.class]) return NO;
    static NSSet *ok; static dispatch_once_t once;
    dispatch_once(&once, ^{
        ok = [NSSet setWithArray:@[@"VIDEO", @"AUDIO", @"ARTICLE", @"DOC", @"DOCUMENT", @"COURSEWARE"]];
    });
    return [ok containsObject:type.uppercaseString];
}

// 自动续学的两个旋钮：多久记一笔、最多记几轮
static const double kCTSAutoGap = 6.0;          // 自动续学：每 6 秒轮一份；服务端只认一条会话
static const double kCTSSubmitGap = 10.0;       // 兜底：两次 submit 至少隔 10s

// 文档类：走 open-resource + submits-resource，服务端按会话时长记账
static BOOL CTSIsDocType(NSString *type) {
    if (![type isKindOfClass:NSString.class]) return NO;
    static NSSet *ok; static dispatch_once_t once;
    dispatch_once(&once, ^{
        ok = [NSSet setWithArray:@[@"PDF", @"OFFICE", @"WORD", @"EXCEL", @"PPT", @"DOC", @"DOCUMENT",
                                   @"ARTICLE", @"H5", @"SCORM", @"IMAGE", @"COURSEWARE", @"FILE",
                                   @"HOMEWORK", @"ASSIGNMENT"]];
    });
    return [ok containsObject:type.uppercaseString];
}

@interface CTSSkipEngine ()
- (void)postPath:(NSString *)path
            body:(NSDictionary *)body
         baseURL:(NSURL *)baseURL
         headers:(NSDictionary<NSString *, NSString *> *)headers
      completion:(void (^)(id _Nullable json, NSInteger status))completion;
- (void)openAndCompleteResource:(NSDictionary *)res
                     activityId:(NSString *)activityId
                       baseURL:(NSURL *)baseURL
                       headers:(NSDictionary<NSString *, NSString *> *)headers;
- (void)rememberSession:(NSString *)token
              sessionId:(NSString *)sessionId
             resourceId:(NSString *)rid
             activityId:(NSString *)act
   activityEnrollmentId:(NSString *)enr;
- (NSDictionary *)submitBodyWithData:(NSNumber *)data;
- (void)fetchSectionPercent:(NSString *)rid completion:(void (^)(double pct, NSString *raw))done;
- (void)fetchPercentForResource:(NSString *)rid completion:(void (^)(double pct, NSString *note))done;
- (void)finishPercent:(id)json status:(NSInteger)status rid:(NSString *)rid
                label:(NSString *)label done:(void (^)(double pct, NSString *note))done;
- (void)openDocumentWithCompletion:(void (^)(NSString *token, NSDictionary *data, NSInteger status, id json))done;
- (void)submitResource:(NSString *)rid activityId:(NSString *)act enrollmentId:(NSString *)enr
                 token:(NSString *)token data:(id)data headers:(NSDictionary *)headers
            completion:(void (^)(id json, NSInteger status))done;
- (NSDictionary *)jwtFields:(NSString *)jwt;
- (NSString *)forgeLearningToken:(NSString *)jwt deltaSeconds:(double)delta alsoTotal:(BOOL)alsoTotal;
- (BOOL)isThrottleReply:(id)json status:(NSInteger)status;
- (NSTimeInterval)noteThrottle:(id)json;
- (NSTimeInterval)submitGapRemaining;
- (NSTimeInterval)throttleRemaining;
- (void)autoTick;
- (void)autoSubmitSession:(NSMutableDictionary *)sess;
- (void)openResource:(NSString *)rid act:(NSString *)act enr:(NSString *)enr
          completion:(void (^)(NSString *token, NSInteger status, id json))done;
- (NSMutableDictionary *)sessionForRid:(NSString *)rid;
- (NSString *)titleForResource:(NSString *)rid;
- (void)fetchSections:(NSArray<NSDictionary *> *)sections index:(NSUInteger)i done:(void (^)(NSInteger found))done;
- (NSInteger)resourceCount;
- (void)finishDiscover:(NSInteger)found;
- (void)pushVideo:(NSString *)rid percent:(double)pct;
- (void)videoSubmitOnce:(NSString *)rid act:(NSString *)act enr:(NSString *)enr token:(NSString *)token
                   secs:(double)secs pct:(double)pct headers:(NSDictionary *)h retry:(BOOL)retry;
- (void)submitWithToken:(NSString *)token sessionId:(NSString *)sess resourceId:(NSString *)rid
             activityId:(NSString *)act enrollment:(NSString *)enr headers:(NSDictionary *)headers
                    data:(NSNumber *)data completion:(void (^)(id json, NSInteger status))done;
@end

@implementation CTSSkipEngine {
    NSMutableDictionary<NSString *, NSNumber *> *_durations;
    NSMutableDictionary<NSString *, NSString *> *_types;
    NSMutableDictionary<NSString *, NSNumber *> *_percents;
    NSMutableDictionary<NSString *, NSDictionary *> *_templates;
    NSMutableSet<NSString *> *_done;
    NSMutableSet<NSString *> *_inflight;
    NSString *_activityId;
    NSString *_enrollmentId;
    NSString *_base;
    NSString *_openPath;
    NSDictionary *_openBody;
    NSDictionary *_openHeaders;
    NSString *_curToken;
    NSString *_curSession;
    NSString *_curRid;
    NSString *_curAct;
    NSString *_curEnr;
    BOOL _curIsDoc;
    double _curAt;
    NSInteger _grindRound;
    BOOL _grindStop;
    BOOL _grindActive;
    NSTimeInterval _throttleUntil;   // 限流解除时刻
    NSInteger _throttleHits;
    NSInteger _docTryIndex;          // 当前阶梯步骤
    NSInteger _docTryCount;          // 当前步骤已重试次数
    NSTimeInterval _lastSubmitAt;    // 上一次 submits 的时间
    NSMutableArray<NSMutableDictionary *> *_autoSessions;  // 自动续学的会话
    NSString *_lastMessage;                                // 最近一句状态
    NSString *_trainPath;                                  // App 的 content/list 请求（扫描用）
    NSDictionary *_trainBody;
    NSDictionary *_trainHeaders;
    BOOL _discovering;
    NSTimeInterval _lastDiscoverAt;
    NSMutableDictionary<NSString *, NSString *> *_titles;   // 资源标题
    BOOL _autoRunning;
    NSInteger _autoTick;
    NSTimeInterval _autoGap;
    NSMutableArray<NSDictionary *> *_candidates;           // 从响应里挖到的可学资源
    NSMutableArray * _discoverCompletions;                 // 扫描等待中的回调
    NSTimeInterval _autoStartedAt;
    BOOL _docRunning;                // 阶梯/计时是否在跑
    NSString *_docRunningRid;        // 在跑的是哪个资源
    NSInteger _docGen;               // 代次：抢占后老回调自动作废
    double _hijackDelta;             // >0 表示已武装 token 劫持
    NSTimeInterval _hijackUntil;     // 劫持有效期
    NSInteger _hijackHits;           // 劫持命中次数
    NSString *_sectionPath;
    NSDictionary *_sectionBody;
    NSDictionary *_sectionHeaders;
    NSURLSession *_session;
    dispatch_queue_t _q;
    NSUInteger _completed;
}

+ (instancetype)shared {
    static CTSSkipEngine *e; static dispatch_once_t once;
    dispatch_once(&once, ^{ e = [CTSSkipEngine new]; });
    return e;
}

- (instancetype)init {
    if ((self = [super init])) {
        _durations = [NSMutableDictionary dictionary];
        _types = [NSMutableDictionary dictionary];
        _autoSessions = [NSMutableArray array];
        _titles = [NSMutableDictionary dictionary];
        _candidates = [NSMutableArray array];
        _discoverCompletions = [NSMutableArray array];
        _percents = [NSMutableDictionary dictionary];
        _templates = [NSMutableDictionary dictionary];
        _done = [NSMutableSet set];
        _inflight = [NSMutableSet set];
        _q = dispatch_queue_create("com.honanq.courseskip", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20;
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

- (NSUInteger)completedCount { @synchronized (self) { return _completed; } }

- (void)report:(NSString *)line {
    CTSLog(@"%@", line);
    @synchronized (self) { _lastMessage = [line copy]; }
    void (^blk)(NSString *) = self.diagnosticBlock;
    if (!blk) return;
    dispatch_async(dispatch_get_main_queue(), ^{ blk(line); });
}

#pragma mark 数据挖掘

static void CTSWalk(id obj, NSUInteger depth, void (^visit)(NSDictionary *d)) {
    if (depth > 20 || obj == nil) return;
    if ([obj isKindOfClass:NSDictionary.class]) {
        visit((NSDictionary *)obj);
        for (id v in [(NSDictionary *)obj allValues]) CTSWalk(v, depth + 1, visit);
    } else if ([obj isKindOfClass:NSArray.class]) {
        for (id v in (NSArray *)obj) CTSWalk(v, depth + 1, visit);
    }
}

- (void)learnFromJSONObject:(id)obj {
    if (!([obj isKindOfClass:NSDictionary.class] || [obj isKindOfClass:NSArray.class])) return;
    __weak typeof(self) weakSelf = self;
    CTSWalk(obj, 0, ^(NSDictionary *d) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        id rid = d[@"id"];
        if ([rid isKindOfClass:NSString.class] || [rid isKindOfClass:NSNumber.class]) {
            NSString *key = [rid description];

            // 资源类型：PDF / OFFICE / ARTICLE / H5 / VIDEO / AUDIO …
            id ty = d[@"type"] ?: d[@"resourceType"] ?: d[@"pandoraType"]
                    ?: d[@"activityResourceType"] ?: d[@"resourceTypeName"];
            if (!ty && [d[@"resource"] isKindOfClass:NSDictionary.class]) {
                ty = ((NSDictionary *)d[@"resource"])[@"type"];
            }
            NSString *up = nil;
            if ([ty isKindOfClass:NSString.class] && [ty length]) {
                up = [ty uppercaseString];
                @synchronized (self) {
                    self->_types[key] = up;
                    for (NSMutableDictionary *c in self->_candidates) {
                        if ([[c[@"id"] description] isEqualToString:key]) {
                            c[@"type"] = up;
                            break;
                        }
                    }
                }
            }

            // 没有类型但文件名是视频、且有 duration → 直接判成视频，不用点开
            if (!up.length && [d[@"files"] isKindOfClass:NSDictionary.class]) {
                NSDictionary *f = (NSDictionary *)d[@"files"];
                NSString *url = [f[@"url"] description].lowercaseString;
                NSNumber *fdur = [f[@"duration"] isKindOfClass:NSNumber.class] ? f[@"duration"] : nil;
                if (fdur.doubleValue > 0 &&
                    ([url hasSuffix:@".mp4"] || [url hasSuffix:@".m3u8"] || [url hasSuffix:@".flv"] ||
                     [url hasSuffix:@".mov"] || [url containsString:@".mp4?"] || [url containsString:@"m3u8"])) {
                    up = @"VIDEO";
                    @synchronized (self) { self->_types[key] = up; }
                }
            }

            // 标题（面板里显示）
            id ttl = d[@"resourceTitle"] ?: d[@"title"] ?: d[@"name"];
            NSString *title = [ttl isKindOfClass:NSString.class] ? ttl : nil;
            if (title.length) {
                @synchronized (self) { self->_titles[key] = title; }
            }

            // 记成候选，供「全章批量」用
            BOOL looksLikeResource = (up && CTSIsLearningType(up)) ||
                                     (title.length && (d[@"files"] || d[@"attachmentFiles"] || d[@"percent"])) ||
                                     (!up && !title.length && (d[@"percent"] || d[@"progress"]));
            if (looksLikeResource) {
                BOOL exists = NO;
                @synchronized (self) {
                    for (NSDictionary *c in self->_candidates) {
                        if ([[c[@"id"] description] isEqualToString:key]) { exists = YES; break; }
                    }
                    if (!exists && self->_candidates.count < 300) {
                        NSMutableDictionary *c = [NSMutableDictionary dictionary];
                        c[@"id"] = key;
                        c[@"type"] = up.length ? up : @"RES";
                        id a2 = d[@"activityId"];
                        if ([a2 isKindOfClass:NSString.class] || [a2 isKindOfClass:NSNumber.class]) c[@"activityId"] = [a2 description];
                        id e2 = d[@"activityEnrollmentId"];
                        if ([e2 isKindOfClass:NSString.class] || [e2 isKindOfClass:NSNumber.class]) c[@"activityEnrollmentId"] = [e2 description];
                        [self->_candidates addObject:c];
                    }
                }
            }

            // 服务端算出来的百分比：percent / progress / completionRate
            for (NSString *pk in @[@"percent", @"progress", @"completionRate", @"studyPercent"]) {
                id p = d[pk];
                NSNumber *pv = nil;
                if ([p isKindOfClass:NSNumber.class]) pv = p;
                else if ([p isKindOfClass:NSString.class] && [p length]) pv = @([p doubleValue]);
                if (pv) { @synchronized (self) { self->_percents[key] = pv; } break; }
            }

            NSNumber *dur = nil;
            if ([d[@"duration"] isKindOfClass:NSNumber.class]) dur = d[@"duration"];
            if (!dur && [d[@"files"] isKindOfClass:NSDictionary.class]) {
                id fd = ((NSDictionary *)d[@"files"])[@"duration"];
                if ([fd isKindOfClass:NSNumber.class]) dur = fd;
            }
            if (!dur && [d[@"resource"] isKindOfClass:NSDictionary.class]) {
                id rd = ((NSDictionary *)d[@"resource"])[@"duration"];
                if ([rd isKindOfClass:NSNumber.class]) dur = rd;
            }
            if (dur && dur.doubleValue > 0) {
                @synchronized (self) { self->_durations[key] = dur; }
            }
        }
        id enr = d[@"activityEnrollmentId"];
        if ([enr isKindOfClass:NSString.class] || [enr isKindOfClass:NSNumber.class]) {
            @synchronized (self) { if (!self->_enrollmentId) self->_enrollmentId = [enr description]; }
        }
        id act = d[@"activityId"];
        if ([act isKindOfClass:NSString.class] || [act isKindOfClass:NSNumber.class]) {
            @synchronized (self) { if (!self->_activityId) self->_activityId = [act description]; }
        }
    });
}

- (NSNumber *)durationForResource:(NSString *)resourceId {
    if (!resourceId) return nil;
    @synchronized (self) { return _durations[resourceId]; }
}

- (NSString *)typeForResource:(NSString *)resourceId {
    if (!resourceId) return nil;
    @synchronized (self) { return _types[resourceId]; }
}

- (double)percentForResource:(NSString *)resourceId {
    if (!resourceId) return -1;
    @synchronized (self) {
        NSNumber *p = _percents[resourceId];
        return p ? p.doubleValue : -1;
    }
}

- (void)noteSectionRequest:(NSString *)path body:(NSDictionary *)body baseURL:(NSURL *)baseURL headers:(NSDictionary *)headers {
    if (!path.length || ![body isKindOfClass:NSDictionary.class]) return;
    @synchronized (self) {
        _sectionPath = path;
        _sectionBody = body;
        _sectionHeaders = headers;
    }
}

- (void)rememberOpen:(NSString *)path body:(NSDictionary *)body baseURL:(NSURL *)baseURL headers:(NSDictionary *)headers {
    if (!path.length || ![body isKindOfClass:NSDictionary.class]) return;
    @synchronized (self) {
        _openPath = path;
        _openBody = body;
        _openHeaders = headers;
        // open-resource = 文档/课件类；time/open = 视频类。路由一键按钮就看这个
        _curIsDoc = [path containsString:@"open-resource"];
    }
}

- (void)noteSubmitTemplate:(NSDictionary *)body forPath:(NSString *)path {
    if (![body isKindOfClass:NSDictionary.class] || body.count == 0) return;
    if (![body[@"data"] isKindOfClass:NSNumber.class] && ![body[@"data"] isKindOfClass:NSString.class]) return;
    @synchronized (self) {
        if (!self->_templates[path]) {
            self->_templates[path] = body;
            CTSLog(@"记录提交模板 %@ -> %@", path, body);
        }
    }
}

- (NSDictionary *)templateForPath:(NSString *)path {
    if (!path) return nil;
    @synchronized (self) { return self->_templates[path]; }
}

- (void)noteBaseURL:(NSURL *)url {
    if (!url.host) return;
    NSString *base = [NSString stringWithFormat:@"%@://%@%@", url.scheme, url.host,
                      url.port ? [NSString stringWithFormat:@":%@", url.port] : @""];
    @synchronized (self) { if (!_base) _base = base; }
}

#pragma mark 网络

- (void)postPath:(NSString *)path
            body:(NSDictionary *)body
         baseURL:(NSURL *)baseURL
         headers:(NSDictionary<NSString *, NSString *> *)headers
      completion:(void (^)(id _Nullable, NSInteger))completion {
    NSString *base = nil;
    @synchronized (self) { base = _base; }
    if (!base && baseURL) {
        base = [NSString stringWithFormat:@"%@://%@%@", baseURL.scheme, baseURL.host,
                baseURL.port ? [NSString stringWithFormat:@":%@", baseURL.port] : @""];
        @synchronized (self) { if (!_base) _base = base; }
    }
    if (!base) { CTSLog(@"no base, skip %@", path); return; }

    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:path]];
    if (!url) return;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"1" forHTTPHeaderField:@"X-CTS-Bypass"];
    for (NSString *k in headers) {
        NSString *lk = k.lowercaseString;
        if ([lk isEqualToString:@"content-type"] || [lk isEqualToString:@"content-length"] ||
            [lk isEqualToString:@"x-cts-bypass"]) continue;
        [req setValue:headers[k] forHTTPHeaderField:k];
    }
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

    NSURLSessionDataTask *task = [_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
            id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            CTSLog(@"POST %@ -> %ld %@", path, (long)code, json ?: err.localizedDescription);
            if (completion) completion(json, code);
        }];
    [task resume];
}

- (NSString *)brief:(id)json {
    if ([json isKindOfClass:NSDictionary.class]) {
        id code = ((NSDictionary *)json)[@"code"];
        id msg = ((NSDictionary *)json)[@"message"] ?: ((NSDictionary *)json)[@"msg"];
        if (!msg) msg = ((NSDictionary *)json)[@"data"];
        NSString *s = [NSString stringWithFormat:@"code=%@ msg=%@", code, msg];
        if (s.length > 160) s = [s substringToIndex:160];
        return s;
    }
    return json ? [json description] : @"(无响应体)";
}

#pragma mark 上报（含自检）

- (void)sendProbes:(NSArray<NSDictionary *> *)payloads
             index:(NSUInteger)idx
             lines:(NSMutableArray<NSString *> *)lines
           baseURL:(NSURL *)baseURL
           headers:(NSDictionary *)headers
        submitPath:(NSString *)submitPath
             label:(NSString *)label {
    if (idx >= payloads.count) {
        NSString *out = [NSString stringWithFormat:@"%@\n%@", label, [lines componentsJoinedByString:@"\n"]];
        [self report:out];
        return;
    }
    __weak typeof(self) ws = self;
    [self postPath:submitPath body:payloads[idx] baseURL:baseURL headers:headers
        completion:^(id json, NSInteger status) {
            __strong typeof(ws) self = ws;
            if (!self) return;
            NSString *line = [NSString stringWithFormat:@"#%lu HTTP %ld %@",
                              (unsigned long)(idx + 1), (long)status, [self brief:json]];
            [lines addObject:line];
            BOOL ok = (status == 200);
            if (ok && [json isKindOfClass:NSDictionary.class]) {
                id c = ((NSDictionary *)json)[@"code"];
                if ([c isKindOfClass:NSNumber.class] && [c integerValue] != 200) ok = NO;
            }
            if (ok) { @synchronized (self) { self->_completed += 1; } }
            [self sendProbes:payloads index:idx + 1 lines:lines baseURL:baseURL
                     headers:headers submitPath:submitPath label:label];
        }];
}

- (void)rememberSession:(NSString *)token
                       sessionId:(NSString *)sessionId
                      resourceId:(NSString *)rid
                      activityId:(NSString *)act
            activityEnrollmentId:(NSString *)enr {
    if (!token.length) return;
    @synchronized (self) {
        _curToken = token;
        _curSession = ([sessionId isEqualToString:@"(null)"] || sessionId.length == 0) ? nil : sessionId;
        _curRid = rid;
        _curAct = act;
        _curEnr = enr;
        _curAt = [NSDate date].timeIntervalSince1970;
    }
}

- (NSDictionary *)submitBodyWithData:(NSNumber *)data {
    NSString *token = nil, *sess = nil, *rid = nil, *act = nil, *enr = nil;
    @synchronized (self) {
        token = _curToken; sess = _curSession; rid = _curRid; act = _curAct; enr = _curEnr;
    }
    if (!token.length) return nil;

    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    NSDictionary *tpl = [self templateForPath:@"/gateway/activity/api/activity-resource/submits-resource"];
    if (tpl) [body addEntriesFromDictionary:tpl];
    body[@"mode"] = @"LEARN";
    if (rid.length) body[@"id"] = rid;
    if (act.length) body[@"activityId"] = act;
    if (enr.length) body[@"activityEnrollmentId"] = enr;
    if (sess.length) body[@"learningSessionId"] = sess;
    body[@"learningToken"] = token;
    body[@"data"] = data ?: @(120);
    return body;
}

- (void)completeResourceWithId:(NSString *)resourceId
                    activityId:(NSString *)activityId
          activityEnrollmentId:(NSString *)enrollmentId
                 learningToken:(NSString *)learningToken
                      resource:(NSDictionary *)resource
                        extras:(NSDictionary *)extras
                    submitPath:(NSString *)submitPath
                       baseURL:(NSURL *)baseURL
                       headers:(NSDictionary *)headers {
    if (resourceId.length == 0 || learningToken.length == 0) return;
    NSString *sess = [extras[@"learningSessionId"] description];
    [self rememberSession:learningToken sessionId:sess resourceId:resourceId
               activityId:activityId activityEnrollmentId:enrollmentId];

    @synchronized (self) {
        if ([_done containsObject:resourceId] || [_inflight containsObject:resourceId]) return;
        [_inflight addObject:resourceId];
    }

    NSNumber *dur = [self durationForResource:resourceId];
    if (!dur || dur.doubleValue < 125) dur = @(125);

    NSDictionary *body = [self submitBodyWithData:dur];
    if (!body) return;

    __weak typeof(self) ws = self;
    [self postPath:submitPath body:body baseURL:baseURL headers:headers
        completion:^(id json, NSInteger status) {
            __strong typeof(ws) self = ws;
            if (!self) return;
            id code = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"code"] : nil;
            BOOL ok = (status == 200 && (![code isKindOfClass:NSNumber.class] || [code integerValue] == 200));
            [self report:[NSString stringWithFormat:@"补报 %@s -> %@ %@", dur,
                          ok ? @"成功" : @"失败", ok ? @"" : [self brief:json]]];
            @synchronized (self) {
                [self->_inflight removeObject:resourceId];
                if (ok) [self->_done addObject:resourceId];
            }
        }];
}

- (void)cacheSessionOnly:(NSString *)resourceId
              activityId:(NSString *)activityId
    activityEnrollmentId:(NSString *)enrollmentId
           learningToken:(NSString *)learningToken
                 extras:(NSDictionary *)extras {
    NSString *sess = [extras[@"learningSessionId"] description];
    [self rememberSession:learningToken sessionId:sess resourceId:resourceId
               activityId:activityId activityEnrollmentId:enrollmentId];

    // 你刚打开的那份，立刻登记成候选，面板里马上能看到并点「开始学习」
    if (!resourceId.length) return;
    @synchronized (self) {
        for (NSDictionary *c in self->_candidates) {
            if ([[c[@"id"] description] isEqualToString:resourceId]) return;
        }
        NSMutableDictionary *c = [NSMutableDictionary dictionary];
        c[@"id"] = resourceId;
        c[@"type"] = self->_types[resourceId] ?: @"DOC";
        if (activityId.length) c[@"activityId"] = activityId;
        if (enrollmentId.length) c[@"activityEnrollmentId"] = enrollmentId;
        [self->_candidates addObject:c];
    }
}

#pragma mark - JWT 时间伪造

static NSString *CTSBase64URLDecode(NSString *seg) {
    NSMutableString *s = [seg mutableCopy];
    [s replaceOccurrencesOfString:@"-" withString:@"+" options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"_" withString:@"/" options:0 range:NSMakeRange(0, s.length)];
    while (s.length % 4 != 0) [s appendString:@"="];
    return s;
}

static NSString *CTSBase64URLEncodeData(NSData *d) {
    NSString *s = [d base64EncodedStringWithOptions:0];
    s = [s stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    s = [s stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    s = [s stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return s;
}

// 把 JWT payload 里的 *_TIME* 字段整体往前挪 deltaMs 毫秒（签名保持原样）
- (NSString *)shiftJWT:(NSString *)jwt deltaMs:(double)deltaMs {
    NSArray *parts = [jwt componentsSeparatedByString:@"."];
    if (parts.count != 3) return nil;
    NSString *b64 = CTSBase64URLDecode(parts[1]);
    NSData *data = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    if (!data) return nil;
    id payload = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![payload isKindOfClass:NSDictionary.class]) return nil;

    NSMutableDictionary *p = [payload mutableCopy];
    BOOL touched = NO;
    for (NSString *k in payload) {
        if (![k isKindOfClass:NSString.class]) continue;
        if (![k containsString:@"TIME"]) continue;
        id v = payload[k];
        if (![v isKindOfClass:NSNumber.class] && ![v isKindOfClass:NSString.class]) continue;
        double num = [v doubleValue];
        if (num < 1e12) continue;                    // 不是毫秒时间戳，跳过
        double shifted = num - deltaMs;
        if (shifted <= 0) continue;
        p[k] = [v isKindOfClass:NSString.class] ? [NSString stringWithFormat:@"%.0f", shifted]
                                                : @((long long)shifted);
        touched = YES;
    }
    if (!touched) return nil;

    NSData *np = [NSJSONSerialization dataWithJSONObject:p options:0 error:nil];
    if (!np) return nil;
    return [NSString stringWithFormat:@"%@.%@.%@", parts[0], CTSBase64URLEncodeData(np), parts[2]];
}

#pragma mark - 单发与回查

- (void)submitWithToken:(NSString *)token sessionId:(NSString *)sess resourceId:(NSString *)rid
             activityId:(NSString *)act enrollment:(NSString *)enr headers:(NSDictionary *)headers
                   data:(NSNumber *)data completion:(void (^)(id, NSInteger))done {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    NSDictionary *tpl = [self templateForPath:@"/gateway/activity/api/activity-resource/submits-resource"];
    if (tpl) [body addEntriesFromDictionary:tpl];
    body[@"mode"] = @"LEARN";
    if (rid.length) body[@"id"] = rid;
    if (act.length) body[@"activityId"] = act;
    if (enr.length) body[@"activityEnrollmentId"] = enr;
    if (sess.length) body[@"learningSessionId"] = sess;
    body[@"learningToken"] = token;
    body[@"data"] = data ?: @(125);

    [self postPath:@"/gateway/activity/api/activity-resource/submits-resource"
              body:body baseURL:nil headers:headers completion:done];
}

- (void)fetchSectionPercent:(NSString *)rid completion:(void (^)(double, NSString *))done {
    [self fetchPercentForResource:rid completion:done];
}

#pragma mark - 文档（PDF / 课件）满分

// App 的接口常量里带了个尾随空格（"/activity-resource/open-resource "），
// 复刻请求前必须削掉，否则服务端 404
static NSString *CTSNormalizePath(NSString *p) {
    if (!p.length) return p;
    NSString *s = p;
    while ([s hasSuffix:@" "] || [s hasSuffix:@"%20"]) {
        s = [s substringToIndex:s.length - ([s hasSuffix:@"%20"] ? 3 : 1)];
    }
    return s;
}

// 服务端 percent 可能是 0~100 也可能是 0~1，两种都算满
static BOOL CTSIsFullPercent(double p) {
    if (p >= 99.5) return YES;
    if (p >= 0.995 && p <= 1.0001) return YES;
    return NO;
}

// section-detail 返回资源数组，activity/detail 是嵌套结构，统一递归找 percent
static double CTSFindPercent(id obj, NSString *rid, BOOL *found, NSUInteger depth) {
    if (depth > 24 || obj == nil || *found) return -1;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        if ([[d[@"id"] description] isEqualToString:rid]) {
            for (NSString *k in @[@"percent", @"progress", @"completionRate", @"studyPercent"]) {
                id v = d[k];
                if ([v isKindOfClass:NSNumber.class] || [v isKindOfClass:NSString.class]) {
                    double p = [v doubleValue];
                    if (p >= 0) { *found = YES; return p; }
                }
            }
        }
        for (id k in d) {
            double p = CTSFindPercent(d[k], rid, found, depth + 1);
            if (*found) return p;
        }
        return -1;
    }
    if ([obj isKindOfClass:NSArray.class]) {
        for (id v in (NSArray *)obj) {
            double p = CTSFindPercent(v, rid, found, depth + 1);
            if (*found) return p;
        }
    }
    return -1;
}

- (void)finishPercent:(id)json status:(NSInteger)status rid:(NSString *)rid
                label:(NSString *)label done:(void (^)(double, NSString *))done {
    BOOL found = NO;
    double p = CTSFindPercent(json, rid, &found, 0);
    if (found) {
        @synchronized (self) { self->_percents[rid] = @(p); }
        if (done) done(p, label);
        return;
    }
    if (done) done(-1, [NSString stringWithFormat:@"%@ HTTP %ld 里没找到该资源", label, (long)status]);
}

- (void)fetchPercentForResource:(NSString *)rid completion:(void (^)(double, NSString *))done {
    if (!rid.length) { if (done) done(-1, @"没有当前资源"); return; }
    NSString *sp = nil, *act = nil;
    NSDictionary *sb = nil, *sh = nil;
    @synchronized (self) { sp = _sectionPath; sb = _sectionBody; sh = _sectionHeaders; act = _curAct; }

    __weak typeof(self) ws = self;
    if (sp.length && [sb isKindOfClass:NSDictionary.class]) {
        [self postPath:sp body:sb baseURL:nil headers:sh completion:^(id json, NSInteger status) {
            __strong typeof(ws) self = ws;
            if (!self) return;
            [self finishPercent:json status:status rid:rid label:@"section-detail" done:done];
        }];
        return;
    }
    if (act.length) {
        [self postPath:@"/gateway/activity/api/activity/detail" body:@{@"id": act}
               baseURL:nil headers:nil completion:^(id json, NSInteger status) {
            __strong typeof(ws) self = ws;
            if (!self) return;
            [self finishPercent:json status:status rid:rid label:@"activity/detail" done:done];
        }];
        return;
    }
    if (done) done(-1, @"还没抓到章节/课程请求，回列表再进一次");
}

// 重新 open 一次：服务端据此新建学习会话，返回新 learningToken
- (void)openDocumentWithCompletion:(void (^)(NSString *, NSDictionary *, NSInteger, id))done {
    NSString *rid = nil, *act = nil, *enr = nil, *path = nil;
    NSDictionary *h = nil;
    @synchronized (self) {
        rid = _curRid; act = _curAct; enr = _curEnr;
        path = _openPath; h = _openHeaders;
    }
    if (!rid.length) { if (done) done(nil, nil, -1, nil); return; }
    path = CTSNormalizePath(path);
    if (![path containsString:@"open-resource"]) {
        path = @"/gateway/activity/api/activity-resource/open-resource";
    }

    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"mode"] = @"LEARN";
    body[@"id"] = rid;
    if (act.length) body[@"activityId"] = act;
    if (enr.length) body[@"activityEnrollmentId"] = enr;

    __weak typeof(self) ws = self;
    [self postPath:path body:body baseURL:nil headers:h completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        NSDictionary *data = nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            id d = ((NSDictionary *)json)[@"data"];
            if ([d isKindOfClass:NSDictionary.class]) data = d;
        }
        NSString *token = [data[@"learningToken"] description];
        if ([token isEqualToString:@"(null)"] || [token isEqualToString:@"<null>"]) token = nil;
        if (data) [self learnFromJSONObject:data];
        if (done) done(token, data, status, json);
    }];
}

// data 传 nil 就完全不带 data 字段（复刻 openFile.vue 的 timeTigger）
- (void)submitResource:(NSString *)rid activityId:(NSString *)act enrollmentId:(NSString *)enr
                 token:(NSString *)token data:(id)data headers:(NSDictionary *)headers
            completion:(void (^)(id, NSInteger))done {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"mode"] = @"LEARN";
    if (rid.length) body[@"id"] = rid;
    if (act.length) body[@"activityId"] = act;
    if (enr.length) body[@"activityEnrollmentId"] = enr;
    if (token.length) body[@"learningToken"] = token;
    if (data) body[@"data"] = data;

    NSString *openPath = nil;
    @synchronized (self) { openPath = _openPath; }
    NSString *submitPath = [CTSNormalizePath(openPath) stringByReplacingOccurrencesOfString:@"open-resource"
                                                                                 withString:@"submits-resource"];
    if (![submitPath containsString:@"submits-resource"]) {
        submitPath = @"/gateway/activity/api/activity-resource/submits-resource";
    }
    if (!headers) { @synchronized (self) { headers = _openHeaders; } }
    @synchronized (self) { _lastSubmitAt = [NSDate date].timeIntervalSince1970; }
    [self postPath:submitPath body:body baseURL:nil headers:headers completion:done];
}

#pragma mark 会话 token 的时间字段

// learningToken 是 HS512 JWT，payload 里带着服务端记账用的时间：
//   TOKEN_START_TIME_KEY / TOKEN_LAST_TRACK_TIME_KEY / TOKEN_TOTAL_TIME_KEY /
//   TOKEN_SESSION_TOTAL_TIME_KEY / TOKEN_RESOURCE_ID_KEY / TOKEN_MODE_KEY
- (NSDictionary *)jwtFields:(NSString *)jwt {
    if (!jwt.length) return nil;
    NSArray *parts = [jwt componentsSeparatedByString:@"."];
    if (parts.count != 3) return nil;
    NSData *d = [[NSData alloc] initWithBase64EncodedString:CTSBase64URLDecode(parts[1]) options:0];
    if (!d) return nil;
    id p = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [p isKindOfClass:NSDictionary.class] ? (NSDictionary *)p : nil;
}

- (void)logTokenFields:(NSString *)token label:(NSString *)label {
    if (!token.length) return;
    NSDictionary *f = [self jwtFields:token];
    if (!f) { [self report:[NSString stringWithFormat:@"%@：不是 JWT，读不到时间字段", label]]; return; }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSArray *keys = [[f allKeys] sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *k in keys) {
        if (![k isKindOfClass:NSString.class]) continue;
        NSString *up = k.uppercaseString;
        if (!([up containsString:@"TIME"] || [up containsString:@"MODE"] || [up containsString:@"RESOURCE"])) continue;
        [parts addObject:[NSString stringWithFormat:@"%@=%@", k, f[k]]];
    }
    NSString *line = [parts componentsJoinedByString:@" | "];
    if (line.length > 420) line = [[line substringToIndex:420] stringByAppendingString:@"…"];
    [self report:[NSString stringWithFormat:@"%@：%@", label, line]];
}

// 把 START/LAST 回拨 delta 秒（可选把两个累计字段直接写成 delta），签名保持原样
- (NSString *)forgeLearningToken:(NSString *)jwt deltaSeconds:(double)delta alsoTotal:(BOOL)alsoTotal {
    NSArray *parts = [jwt componentsSeparatedByString:@"."];
    if (parts.count != 3) return nil;
    NSDictionary *fields = [self jwtFields:jwt];
    if (!fields) return nil;

    NSMutableDictionary *p = [fields mutableCopy];
    double nowMs = [NSDate date].timeIntervalSince1970 * 1000.0;
    NSInteger touched = 0;
    for (NSString *k in fields) {
        if (![k isKindOfClass:NSString.class]) continue;
        NSString *up = k.uppercaseString;
        id v = fields[k];
        if ([up containsString:@"START_TIME"] || [up containsString:@"LAST_TRACK"]) {
            p[k] = @((long long)(nowMs - delta * 1000.0));
            touched += 1;
        } else if (alsoTotal && [up containsString:@"TOTAL_TIME"]) {
            p[k] = [v isKindOfClass:NSString.class] ? [NSString stringWithFormat:@"%.0f", delta]
                                                   : @((long long)delta);
            touched += 1;
        }
    }
    if (touched == 0) return nil;

    NSData *nb = [NSJSONSerialization dataWithJSONObject:p options:0 error:nil];
    if (!nb) return nil;
    return [NSString stringWithFormat:@"%@.%@.%@", parts[0], CTSBase64URLEncodeData(nb), parts[2]];
}

#pragma mark 限流

- (BOOL)isThrottleReply:(id)json status:(NSInteger)status {
    NSString *msg = nil;
    if ([json isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)json;
        msg = [d[@"message"] description];
        if (!msg || [msg isEqualToString:@"(null)"]) msg = [d[@"msg"] description];
        id code = d[@"code"];
        if ([code isKindOfClass:NSNumber.class] && [code integerValue] == 200) {
            return [msg containsString:@"繁忙"] || [msg containsString:@"稍后"] || [msg containsString:@"频繁"];
        }
    }
    if (!msg.length) return (status == 429);
    return [msg containsString:@"繁忙"] || [msg containsString:@"稍后"] || [msg containsString:@"频繁"];
}

// 返回需要等多少秒
- (NSTimeInterval)noteThrottle:(id)json {
    NSTimeInterval wait = 0;
    @synchronized (self) {
        _throttleHits += 1;
        wait = 20.0 * _throttleHits;             // 20s → 40s → 60s …
        if (wait > 90) wait = 90;
        _throttleUntil = [NSDate date].timeIntervalSince1970 + wait;
    }
    return wait;
}

- (NSTimeInterval)submitGapRemaining {
    @synchronized (self) {
        NSTimeInterval r = kCTSSubmitGap - ([NSDate date].timeIntervalSince1970 - _lastSubmitAt);
        return r > 0 ? r : 0;
    }
}

- (NSTimeInterval)throttleRemaining {
    @synchronized (self) {
        NSTimeInterval r = _throttleUntil - [NSDate date].timeIntervalSince1970;
        return r > 0 ? r : 0;
    }
}

#pragma mark 自动续学（服务端只认真实秒数，就自动帮它记满）

// 日志实证（v2.8 真机）：
//   伪造 token              → code=500 业务繁忙（服务端验签，改账本行不通）
//   data=7200               → code=200，但只记 5.00% ≈ 6 秒（data 被无视）
//   原样提交                → code=200，记 5.83% ≈ 7 秒（= 距上次记账的真实秒数）
//   94.17 + 5.83 = 100      → 每份 PDF 的学时需求就是 120 秒
// 结论：不能骗，只能自动帮它把 120 秒走完；而且每个资源独立会话，可以并行。

- (NSString *)lastMessage {
    @synchronized (self) { return _lastMessage; }
}

#pragma mark 培训班扫描

- (void)noteTrainingContext:(NSString *)path body:(NSDictionary *)body
                    headers:(NSDictionary<NSString *, NSString *> *)headers {
    if (!path.length) return;
    @synchronized (self) {
        _trainPath = path;
        _trainBody = body;
        _trainHeaders = headers;
    }
}

// 从 content/list 的返回里挑出所有「章节」节点
static void CTSCollectSections(id obj, NSUInteger depth, NSMutableArray *out) {
    if (depth > 20 || obj == nil) return;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        NSString *ty = [d[@"type"] description].uppercaseString;
        id sid = d[@"id"] ?: d[@"sectionId"];
        id act = d[@"activityId"];
        if ([ty containsString:@"SECTION"] && sid && act) {
            NSMutableDictionary *n = [NSMutableDictionary dictionary];
            n[@"sectionId"] = [sid description];
            n[@"activityId"] = [act description];
            if (d[@"name"] || d[@"title"]) n[@"title"] = [d[@"name"] ?: d[@"title"] description];
            [out addObject:n];
            return;
        }
        for (id k in d) CTSCollectSections(d[k], depth + 1, out);
        return;
    }
    if ([obj isKindOfClass:NSArray.class]) {
        for (id v in (NSArray *)obj) CTSCollectSections(v, depth + 1, out);
    }
}

- (void)discoverResourcesWithCompletion:(void (^)(NSInteger))done {
    NSString *path = nil;
    NSDictionary *body = nil, *h = nil;
    BOOL busy = NO, throttled = NO;
    @synchronized (self) {
        busy = _discovering;
        throttled = ([NSDate date].timeIntervalSince1970 - _lastDiscoverAt < 30);
        if (!busy) {
            _discovering = YES;
            _lastDiscoverAt = [NSDate date].timeIntervalSince1970;
            path = _trainPath; body = _trainBody; h = _trainHeaders;
        }
        if (done) [_discoverCompletions addObject:[done copy]];
    }
    if (busy) return;                       // 正在扫，扫完统一回调
    if (throttled) {                        // 刚扫过：直接回报当前数量
        [self finishDiscover:[self resourceCount]];
        return;
    }
    if (!path.length) {
        [self report:@"先打开一次培训班的课程列表，再扫描"];
        [self finishDiscover:[self resourceCount]];
        return;
    }

    [self report:@"开始扫描本班全部章节…"];
    __weak typeof(self) ws = self;
    [self postPath:path body:body baseURL:nil headers:h completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        [self learnFromJSONObject:json];

        NSMutableArray *sections = [NSMutableArray array];
        CTSCollectSections(json, 0, sections);
        if (!sections.count) {
            [self report:[NSString stringWithFormat:@"没解析出章节（HTTP %ld）", (long)status]];
            [self finishDiscover:[self resourceCount]];
            return;
        }
        [self report:[NSString stringWithFormat:@"发现 %lu 个章节，逐个拉资源…",
                      (unsigned long)sections.count]];
        [self fetchSections:sections index:0 done:done];
    }];
}

- (NSInteger)resourceCount {
    @synchronized (self) { return (NSInteger)_candidates.count; }
}

- (void)finishDiscover:(NSInteger)found {
    NSArray *blocks = nil;
    @synchronized (self) {
        _discovering = NO;
        blocks = [_discoverCompletions copy];
        [_discoverCompletions removeAllObjects];
    }
    for (void (^b)(NSInteger) in blocks) b(found);
}

- (void)fetchSections:(NSArray<NSDictionary *> *)sections index:(NSUInteger)i done:(void (^)(NSInteger))done {
    if (i >= sections.count || i > 30) {
        NSInteger n = [self resourceCount];
        [self report:[NSString stringWithFormat:@"扫描完成，共 %ld 份资源", (long)n]];
        [self finishDiscover:n];
        return;
    }
    NSDictionary *sec = sections[i];
    NSDictionary *body = @{@"activityId": sec[@"activityId"], @"sectionId": sec[@"sectionId"]};
    NSDictionary *h = nil;
    @synchronized (self) { h = _trainHeaders; }

    __weak typeof(self) ws = self;
    [self postPath:@"/gateway/activity/api/training/section-detail" body:body
           baseURL:nil headers:h completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        [self learnFromJSONObject:json];
        [self fetchSections:sections index:i + 1 done:done];
    }];
}

#pragma mark 视频：滑杆直接改进度

- (void)seekVideo:(NSString *)rid percent:(double)pct {
    [self pushVideo:rid percent:pct];
}

// 真机实证（v3.8）：只有一种形状被服务端认——
//   time/open 拿 token  →  time/submit {mode,id,activityId,activityEnrollmentId,learningToken,data:<数字秒>}
//   （A 无 id 无 token → 业务繁忙；B 字符串秒 → 业务繁忙；C 数字秒 → 200 且 percent 直接到 100）
// 所以这里只发 C，撞"业务繁忙"就 2 秒后重试一次，不再四种形状乱轰。


- (void)pushVideo:(NSString *)rid percent:(double)pct {
    if (!rid.length) return;
    pct = MAX(0.0, MIN(100.0, pct));
    [self markResource:rid asType:@"VIDEO"];

    NSNumber *dur = [self durationForResource:rid];
    double total = dur.doubleValue > 0 ? dur.doubleValue : 7200.0;
    double secs = MAX(1.0, total * pct / 100.0);

    NSString *act = nil, *enr = nil;
    @synchronized (self) { act = _curAct; enr = _curEnr; }
    NSDictionary *cand = nil;
    @synchronized (self) {
        for (NSDictionary *c in _candidates) {
            if ([[c[@"id"] description] isEqualToString:rid]) { cand = c; break; }
        }
    }
    if (!act.length && cand) act = cand[@"activityId"];
    if (!enr.length && cand) enr = cand[@"activityEnrollmentId"];

    NSDictionary *h = nil;
    @synchronized (self) { h = _trainHeaders; }

    [self report:[NSString stringWithFormat:@"视频 %@ → %.0f%%（data=%.0fs）",
                  [self titleForResource:rid] ?: rid, pct, secs]];

    NSMutableDictionary *open = [NSMutableDictionary dictionary];
    open[@"mode"] = @"LEARN";
    open[@"id"] = rid;
    if (act.length) open[@"activityId"] = act;
    if (enr.length) open[@"activityEnrollmentId"] = enr;

    __weak typeof(self) ws = self;
    [self postPath:@"/gateway/activity/api/learn/attendance/time/open" body:open
           baseURL:nil headers:h completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        NSDictionary *data = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"data"] : nil;
        NSString *token = [data isKindOfClass:NSDictionary.class] ? [data[@"learningToken"] description] : nil;
        if (!token.length) {
            [self report:[NSString stringWithFormat:@"视频 open 失败（HTTP %ld）：%@", (long)status, [self brief:json]]];
            return;
        }
        [self videoSubmitOnce:rid act:act enr:enr token:token secs:secs pct:pct headers:h retry:YES];
    }];
}

- (void)videoSubmitOnce:(NSString *)rid act:(NSString *)act enr:(NSString *)enr token:(NSString *)token
                   secs:(double)secs pct:(double)pct headers:(NSDictionary *)h retry:(BOOL)retry {
    NSMutableDictionary *sub = [NSMutableDictionary dictionary];
    sub[@"mode"] = @"LEARN";
    sub[@"id"] = rid;
    if (act.length) sub[@"activityId"] = act;
    if (enr.length) sub[@"activityEnrollmentId"] = enr;
    sub[@"learningToken"] = token;
    sub[@"data"] = @(floor(secs));          // ← 数字，不是字符串

    __weak typeof(self) ws = self;
    [self postPath:@"/gateway/activity/api/learn/attendance/time/submit" body:sub
           baseURL:nil headers:h completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        id code = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"code"] : nil;
        BOOL ok = (status == 200 && (![code isKindOfClass:NSNumber.class] || [code integerValue] == 200));
        [self report:[NSString stringWithFormat:@"视频上报 %.0f%% → HTTP %ld %@", pct, (long)status,
                      ok ? @"200" : [self brief:json]]];

        if (ok) { [self refreshProgress]; return; }
        if (retry && [self isThrottleReply:json status:status]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __strong typeof(ws) self2 = ws;
                if (!self2) return;
                [self2 videoSubmitOnce:rid act:act enr:enr token:token secs:secs pct:pct
                               headers:h retry:NO];
            });
        }
    }];
}

- (void)autoCompleteResource:(NSString *)rid {
    if (!rid.length) return;
    NSDictionary *cand = nil;
    @synchronized (self) {
        for (NSDictionary *c in _candidates) {
            if ([[c[@"id"] description] isEqualToString:rid]) { cand = c; break; }
        }
    }
    NSMutableDictionary *sess = [self sessionForRid:rid];
    if (!sess) {
        sess = [NSMutableDictionary dictionary];
        sess[@"rid"] = rid;
        @synchronized (self) { [_autoSessions addObject:sess]; }
    }
    NSString *act = cand[@"activityId"], *enr = cand[@"activityEnrollmentId"];
    if (!act.length || !enr.length) {
        @synchronized (self) { act = act.length ? act : _curAct; enr = enr.length ? enr : _curEnr; }
    }
    sess[@"act"] = act ?: @"";
    sess[@"enr"] = enr ?: @"";
    sess[@"done"] = @NO;
    sess[@"fails"] = @0;
    sess[@"nextAt"] = @0;          // 立刻可提交，不等冷却
    {
        NSString *t = [self typeForResource:rid];
        sess[@"kind"] = ([t isEqualToString:@"VIDEO"] || [t isEqualToString:@"AUDIO"]) ? @"video" : @"doc";
    }

    // 就是当前打开的那份的话，直接把会话 token 给它省一次 open
    BOOL isCurrent = NO;
    NSString *token = nil;
    @synchronized (self) {
        isCurrent = [_curRid isEqualToString:rid];
        token = _curToken;
    }
    if (isCurrent && token.length) sess[@"token"] = token;

    [self report:[NSString stringWithFormat:@"加入续学：%@", [self titleForResource:rid] ?: rid]];
    [self startAutoIfNeeded];
}

- (void)stopResource:(NSString *)rid {
    NSMutableDictionary *sess = [self sessionForRid:rid];
    if (!sess) return;
    @synchronized (self) { sess[@"done"] = @YES; }
    [self report:[NSString stringWithFormat:@"停了：%@", [self titleForResource:rid] ?: rid]];
}

- (void)markResource:(NSString *)rid asType:(NSString *)type {
    if (!rid.length || !type.length) return;
    NSString *up = [type uppercaseString];
    @synchronized (self) {
        // 文档标记不许把已知的视频覆盖掉
        NSString *old = self->_types[rid];
        if ([up isEqualToString:@"DOC"] && old.length && ![old isEqualToString:@"RES"]) return;
        self->_types[rid] = up;
        BOOL exists = NO;
        for (NSDictionary *c in self->_candidates) {
            if ([[c[@"id"] description] isEqualToString:rid]) { exists = YES; break; }
        }
        if (!exists) {
            NSMutableDictionary *c = [NSMutableDictionary dictionary];
            c[@"id"] = rid;
            c[@"type"] = up;
            [self->_candidates addObject:c];
        } else {
            // 换上真实类型，并确保不是被当成 RES 的那条
            for (NSMutableDictionary *c in self->_candidates) {
                if ([[c[@"id"] description] isEqualToString:rid]) { c[@"type"] = up; break; }
            }
        }
    }
}

- (NSString *)currentVideoResourceId {
    NSString *rid = nil;
    @synchronized (self) { rid = _curRid; }
    if (!rid.length) return nil;
    NSString *ty = [self typeForResource:rid];
    return ty.length ? rid : nil;
}

- (double)durationForCurrentVideoOrDefault:(double)fallback {
    NSString *rid = [self currentVideoResourceId];
    NSNumber *d = rid ? [self durationForResource:rid] : nil;
    return d.doubleValue > 0 ? d.doubleValue : fallback;
}

- (NSString *)titleForResource:(NSString *)rid {
    if (!rid.length) return nil;
    @synchronized (self) { return _titles[rid]; }
}

- (NSArray<NSDictionary *> *)progressSnapshot {
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    NSArray *cands = nil, *sesses = nil;
    @synchronized (self) {
        cands = [_candidates copy];
        sesses = [_autoSessions copy];
    }
    for (NSDictionary *c in cands) {
        NSString *rid = [c[@"id"] description];
        if (!rid.length) continue;

        NSString *ty = nil;
        @synchronized (self) { ty = self->_types[rid]; }
        if (!ty.length) ty = [c[@"type"] description];
        if (!ty.length) ty = @"RES";

        // 类型不明但挖到了时长 → 只可能是音视频（PDF/课件没有 duration）
        BOOL known = [ty isEqualToString:@"VIDEO"] || [ty isEqualToString:@"AUDIO"] ||
                     [ty isEqualToString:@"PDF"] || [ty isEqualToString:@"OFFICE"] ||
                     [ty isEqualToString:@"ARTICLE"] || [ty isEqualToString:@"H5"] ||
                     [ty isEqualToString:@"SCORM"] || [ty isEqualToString:@"IMAGE"] ||
                     [ty isEqualToString:@"DOC"];
        if (!known) {
            NSNumber *dur = [self durationForResource:rid];
            if (dur.doubleValue > 0) ty = @"VIDEO";
        }

        double pct = [self percentForResource:rid];
        BOOL running = NO;
        for (NSMutableDictionary *s in sesses) {
            if ([[s[@"rid"] description] isEqualToString:rid] && ![s[@"done"] boolValue]) { running = YES; break; }
        }

        NSMutableDictionary *row = [NSMutableDictionary dictionary];
        row[@"id"] = rid;
        row[@"type"] = ty;
        NSString *title = [self titleForResource:rid];
        row[@"title"] = title.length ? title : rid;
        row[@"percent"] = @(pct);
        row[@"running"] = @(running);
        row[@"full"] = @(CTSIsFullPercent(pct));
        [out addObject:row];
    }
    return out;
}

// 清空全部：条目、会话、进度缓存全清，任务停掉
- (void)clearAll {
    @synchronized (self) {
        [_autoSessions removeAllObjects];
        [_candidates removeAllObjects];
        [_percents removeAllObjects];
        [_titles removeAllObjects];
        _autoRunning = NO;
        _discovering = NO;
        _docRunning = NO;
    }
    [self report:@"已清空全部条目"];
}

// 清空已完成：把满 100% 的从面板里移除（同时释放它们的会话）
- (void)clearCompleted {
    @synchronized (self) {
        NSMutableArray *keep = [NSMutableArray array];
        NSInteger removed = 0;
        for (NSDictionary *c in self->_candidates) {
            NSString *rid = [c[@"id"] description];
            if (CTSIsFullPercent([self percentForResource:rid])) { removed += 1; continue; }
            [keep addObject:c];
        }
        self->_candidates = keep;

        NSMutableArray *keepS = [NSMutableArray array];
        for (NSMutableDictionary *sess in self->_autoSessions) {
            NSString *rid = sess[@"rid"];
            if (CTSIsFullPercent([self percentForResource:rid]) || [sess[@"done"] boolValue]) continue;
            [keepS addObject:sess];
        }
        self->_autoSessions = keepS;
        if (!keepS.count) self->_autoRunning = NO;
    }
    [self report:@"已清空完成项"];
}

- (BOOL)isCurrentDocumentActive {
    NSString *rid = nil;
    @synchronized (self) { rid = _curRid; }
    NSMutableDictionary *sess = [self sessionForRid:rid];
    return sess != nil && ![sess[@"done"] boolValue];
}

- (BOOL)hasCurrentDocument {
    @synchronized (self) {
        return _curIsDoc && _curRid.length > 0 && _curToken.length > 0;
    }
}

- (NSInteger)activeSessionCount {
    @synchronized (self) {
        NSInteger n = 0;
        for (NSMutableDictionary *s in _autoSessions) {
            if (![s[@"done"] boolValue]) n += 1;
        }
        return n;
    }
}

// 递归数「本节已完成 X/Y」：只统计同时带 id 和 percent 的那一层
static void CTSCountProgress(id obj, NSUInteger depth, NSUInteger *total, NSUInteger *done) {
    if (depth > 24 || obj == nil) return;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        id pct = d[@"percent"] ?: d[@"progress"];
        if (d[@"id"] && pct) {
            (*total) += 1;
            if (CTSIsFullPercent([pct doubleValue])) (*done) += 1;
            return;
        }
        for (id k in d) CTSCountProgress(d[k], depth + 1, total, done);
        return;
    }
    if ([obj isKindOfClass:NSArray.class]) {
        for (id v in (NSArray *)obj) CTSCountProgress(v, depth + 1, total, done);
    }
}

- (void)refreshProgress {
    NSString *sp = nil, *act = nil;
    NSDictionary *sb = nil, *sh = nil;
    @synchronized (self) { sp = _sectionPath; sb = _sectionBody; sh = _sectionHeaders; act = _curAct; }

    __weak typeof(self) ws = self;
    void (^handle)(id, NSInteger) = ^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        [self learnFromJSONObject:json];          // 面板的条目/标题/percent 都从这次响应里挖
        if ([json isKindOfClass:NSDictionary.class]) {
            id d = ((NSDictionary *)json)[@"data"];
            if (d) [self learnFromJSONObject:d];
        }
        NSUInteger total = 0, done = 0;
        CTSCountProgress(json, 0, &total, &done);
        if (total == 0) {
            [self report:[NSString stringWithFormat:@"刷新：没读到进度（HTTP %ld）", (long)status]];
            return;
        }
        [self report:[NSString stringWithFormat:@"本节进度 %lu/%lu 已完成",
                      (unsigned long)done, (unsigned long)total]];
    };

    if (sp.length && [sb isKindOfClass:NSDictionary.class]) {
        [self postPath:sp body:sb baseURL:nil headers:sh completion:handle];
        return;
    }
    if (act.length) {
        [self postPath:@"/gateway/activity/api/activity/detail" body:@{@"id": act}
               baseURL:nil headers:nil completion:handle];
        return;
    }
    [self report:@"刷新：还没抓到章节请求，先展开一次章节"];
}

- (NSMutableDictionary *)sessionForRid:(NSString *)rid {
    if (!rid.length) return nil;
    @synchronized (self) {
        for (NSMutableDictionary *s in _autoSessions) {
            if ([s[@"rid"] isEqualToString:rid]) return s;
        }
        return nil;
    }
}

- (void)openResource:(NSString *)rid act:(NSString *)act enr:(NSString *)enr
          completion:(void (^)(NSString *, NSInteger, id))done {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"mode"] = @"LEARN";
    body[@"id"] = rid;
    if (act.length) body[@"activityId"] = act;
    if (enr.length) body[@"activityEnrollmentId"] = enr;

    NSString *path = nil;
    NSDictionary *h = nil;
    @synchronized (self) { path = _openPath; h = _openHeaders; }
    path = CTSNormalizePath(path);
    if (![path containsString:@"open-resource"]) {
        path = @"/gateway/activity/api/activity-resource/open-resource";
    }

    [self postPath:path body:body baseURL:nil headers:h completion:^(id json, NSInteger status) {
        NSDictionary *data = nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            id d = ((NSDictionary *)json)[@"data"];
            if ([d isKindOfClass:NSDictionary.class]) data = d;
        }
        NSString *token = [data[@"learningToken"] description];
        if ([token isEqualToString:@"(null)"] || [token isEqualToString:@"<null>"]) token = nil;
        if (data) [self learnFromJSONObject:data];
        if (done) done(token, status, json);
    }];
}

- (void)autoCompleteDocument {
    NSString *rid = nil, *token = nil, *act = nil, *enr = nil, *ty = nil;
    @synchronized (self) {
        rid = _curRid; token = _curToken; act = _curAct; enr = _curEnr;
        ty = rid.length ? _types[rid] : nil;
    }
    if (!rid.length) { [self report:@"先点开一次文档，再点 100%"]; return; }

    NSMutableDictionary *sess = [self sessionForRid:rid];
    if (!sess) {
        sess = [NSMutableDictionary dictionary];
        sess[@"rid"] = rid;
        @synchronized (self) { [_autoSessions addObject:sess]; }
    }
    sess[@"act"] = act ?: @"";
    sess[@"enr"] = enr ?: @"";
    if (token.length) sess[@"token"] = token;
    sess[@"done"] = @NO;
    sess[@"fails"] = @0;

    [self report:[NSString stringWithFormat:@"开始自动续学：%@（%@），约 2 分钟到 100%%，可以退到列表不管",
                  rid, ty.length ? ty : @"类型未知"]];
    [self startAutoIfNeeded];
}

- (void)autoCompleteSection {
    NSMutableArray<NSDictionary *> *cands = nil;
    @synchronized (self) { cands = [_candidates copy]; }
    if (!cands.count) {
        [self report:@"还没挖到章节资源：先展开一次章节，再长按 100%"];
        return;
    }
    NSInteger n = 0;
    NSString *act = nil, *enr = nil;
    @synchronized (self) { act = _curAct; enr = _curEnr; }
    for (NSDictionary *c in cands) {
        NSString *rid = [c[@"id"] description];
        if (!rid.length) continue;

        NSString *ty = [c[@"type"] description].uppercaseString;
        @synchronized (self) {
            NSString *t2 = self->_types[rid];
            if (t2.length) ty = t2;
        }
        if (!ty.length) ty = @"RES";

        // 视频/音频也进同一个队列，由 tick 轮转着推（每轮只发一发，不再各自抢先）
        BOOL isVideo = [ty isEqualToString:@"VIDEO"] || [ty isEqualToString:@"AUDIO"];
        if ([self sessionForRid:rid]) continue;
        double pct = [self percentForResource:rid];
        if (CTSIsFullPercent(pct)) continue;
        NSMutableDictionary *sess = [NSMutableDictionary dictionary];
        sess[@"rid"] = rid;
        sess[@"act"] = c[@"activityId"] ?: (act ?: @"");
        sess[@"enr"] = c[@"activityEnrollmentId"] ?: (enr ?: @"");
        sess[@"done"] = @NO;
        sess[@"fails"] = @0;
        sess[@"kind"] = isVideo ? @"video" : @"doc";
        @synchronized (self) { [_autoSessions addObject:sess]; }
        n += 1;
    }
    if (n == 0) { [self report:@"章节里没有待刷的资源"]; return; }
    [self report:[NSString stringWithFormat:@"批量开始：%ld 个资源（文档轮转续学 + 视频直接推 100%%）", (long)n]];
    [self startAutoIfNeeded];
}

- (BOOL)autoRunning {
    @synchronized (self) { return _autoRunning; }
}

- (void)startAutoIfNeeded {
    BOOL start = NO;
    @synchronized (self) {
        if (!_autoRunning) {
            _autoRunning = YES;
            _autoTick = 0;
            _autoGap = kCTSAutoGap;
            _autoStartedAt = [NSDate date].timeIntervalSince1970;
            start = YES;
        }
    }
    if (start) { [self report:@"自动续学已启动（每 6 秒记一笔）"]; [self autoTick]; }
}

- (void)stopAuto {
    @synchronized (self) {
        _autoRunning = NO;
        [_autoSessions removeAllObjects];
    }
    [self report:@"自动续学已停"];
}

- (void)autoTick {
    NSMutableArray<NSMutableDictionary *> *snapshot = nil;
    NSInteger tick = 0;
    BOOL running = NO;
    @synchronized (self) {
        running = _autoRunning;
        tick = ++_autoTick;
        snapshot = [_autoSessions copy];
    }
    if (!running) return;

    NSMutableArray<NSMutableDictionary *> *alive = [NSMutableArray array];
    for (NSMutableDictionary *sess in snapshot) {
        if ([sess[@"done"] boolValue]) continue;
        [alive addObject:sess];
    }
    if (!alive.count) {
        [self report:@"自动续学全部完成"];
        @synchronized (self) { _autoRunning = NO; }
        [self refreshProgress];
        return;
    }
    NSTimeInterval elapsed = [NSDate date].timeIntervalSince1970 - _autoStartedAt;
    if (elapsed > 45 * 60) {                 // 45 分钟兜底，条目多也够
        [self report:@"自动续学跑了 45 分钟，先停。没满的再点一次「全章续学」"];
        @synchronized (self) { _autoRunning = NO; }
        return;
    }

    // 用缓存里的 percent 判断哪些已经满了（refreshProgress 会把整章的 percent 都更新）
    for (NSMutableDictionary *sess in alive) {
        NSString *rid = sess[@"rid"];
        if (CTSIsFullPercent([self percentForResource:rid])) {
            @synchronized (self) { sess[@"done"] = @YES; }
            [self report:[NSString stringWithFormat:@"%@ 已 100%%", [self titleForResource:rid] ?: rid]];
        }
    }

    // 关键：服务端同一用户同一时刻只结算一条学习会话（并发发多份，其余全回"业务繁忙"）。
    // 所以每轮只发一发，按"最久没被提交过"的顺序轮转——
    // 这样所有条目会一起往上爬，而不是一份爬到 100% 再轮到下一份。
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableDictionary *pick = nil;
    for (NSMutableDictionary *sess in alive) {
        NSTimeInterval nextAt = [sess[@"nextAt"] doubleValue];
        if (nextAt > now) continue;                       // 这份还在冷却
        NSTimeInterval lastTry = [sess[@"lastTry"] doubleValue];
        if (!pick || lastTry < [pick[@"lastTry"] doubleValue]) {
            // 已经满 100% 的不要占用轮次
            if (!CTSIsFullPercent([self percentForResource:sess[@"rid"]])) pick = sess;
        }
    }
    if (pick) {
        pick[@"lastTry"] = @(now);
        NSString *rid = pick[@"rid"];
        BOOL isVideo = [pick[@"kind"] isEqualToString:@"video"] ||
                       [[self typeForResource:rid] isEqualToString:@"VIDEO"] ||
                       [[self typeForResource:rid] isEqualToString:@"AUDIO"];
        [self report:[NSString stringWithFormat:@"本轮%@：%@",
                      isVideo ? @"推视频" : @"记账",
                      [self titleForResource:rid] ?: rid]];
        if (isVideo) {
            [self pushVideo:rid percent:100];     // 视频只要百分比，一次推满
        } else {
            [self autoSubmitSession:pick];
        }
    }

    // 每 3 轮刷一次整章进度：一次 section-detail 就把所有条目的 percent 都更新了
    if (tick % 2 == 0) [self refreshProgress];

    __weak typeof(self) ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_autoGap * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(ws) self = ws;
        if (!self) return;
        [self autoTick];
    });
}

// 文档会话：每份资源最多挂 2 条会话（tokens 数组），轮流提交。
// 依据：服务端每条 submit 只记"距该会话上次记账的秒数"，
// 两条会话各自计时，若服务端按 enrollment 累加，时钟就相当于走了两倍。
- (void)autoSubmitSession:(NSMutableDictionary *)sess {
    NSString *rid = sess[@"rid"];
    NSString *act = sess[@"act"];
    NSString *enr = sess[@"enr"];
    if (!rid.length) return;

    NSMutableArray *tokens = sess[@"tokens"];
    if (![tokens isKindOfClass:NSMutableArray.class]) {
        tokens = [NSMutableArray array];
        sess[@"tokens"] = tokens;
    }

    // 第一条 token：优先借 App 刚打开那份的，省一次 open
    if (tokens.count == 0) {
        NSString *curRid = nil, *curToken = nil;
        @synchronized (self) { curRid = _curRid; curToken = _curToken; }
        if (curRid.length && [curRid isEqualToString:rid] && curToken.length) {
            [tokens addObject:[@{@"tk": curToken, @"last": @0} mutableCopy]];
        }
    }

    NSDictionary *h = nil;
    @synchronized (self) { h = _trainHeaders; }
    if (![h isKindOfClass:NSDictionary.class]) {
        @synchronized (self) { h = _openHeaders; }
    }

    __weak typeof(self) ws = self;

    // 没有 token：本轮只 open（下一轮再提交，避免同轮 open+submit 撞车）
    if (tokens.count == 0) {
        [self openResource:rid act:act enr:enr completion:^(NSString *tk, NSInteger status, id json) {
            CTSSkipEngine *me = ws;
            if (!me) return;
            if (!tk.length) {
                NSInteger f = [sess[@"fails"] integerValue] + 1;
                sess[@"fails"] = @(f);
                if (f == 1) [me report:[NSString stringWithFormat:@"%@ open 失败（HTTP %ld），下一轮再试", rid, (long)status]];
                if (f > 6) sess[@"done"] = @YES;
                return;
            }
            [tokens addObject:[@{@"tk": tk, @"last": @0} mutableCopy]];
            sess[@"fails"] = @0;
            sess[@"opened"] = @([NSDate date].timeIntervalSince1970);
        }];
        return;
    }

    // 已经有一条在跑，且开了 20 秒以上 → 再开第二条会话（叠加计时的关键）
    BOOL needSecond = NO;
    if (tokens.count == 1) {
        double openedAt = [sess[@"opened"] doubleValue];
        if (openedAt > 0 && [NSDate date].timeIntervalSince1970 - openedAt > 20) needSecond = YES;
    } else if (tokens.count >= 2) {
        sess[@"opened"] = sess[@"opened"] ?: @([NSDate date].timeIntervalSince1970);
    }

    // 挑最久没被提交过的那条 token
    NSMutableDictionary *slot = nil;
    for (NSMutableDictionary *t2 in tokens) {
        if (!slot || [t2[@"last"] doubleValue] < [slot[@"last"] doubleValue]) slot = t2;
    }
    if (!slot) return;
    slot[@"last"] = @([NSDate date].timeIntervalSince1970);

    [self submitResource:rid activityId:act enrollmentId:enr token:slot[@"tk"] data:nil headers:h
              completion:^(id json, NSInteger code) {
        CTSSkipEngine *me = ws;
        if (!me) return;
        BOOL throttled = [me isThrottleReply:json status:code];
        BOOL ok = (code == 200);
        if (ok && [json isKindOfClass:NSDictionary.class]) {
            id c = ((NSDictionary *)json)[@"code"];
            if ([c isKindOfClass:NSNumber.class] && [c integerValue] != 200) ok = NO;
        }

        // 返回里会带一条新的 learningToken，用它替换旧的（旧的很可能已被消费）
        NSString *fresh = nil;
        if ([json isKindOfClass:NSDictionary.class]) {
            NSDictionary *d = ((NSDictionary *)json)[@"data"];
            if ([d isKindOfClass:NSDictionary.class]) fresh = [d[@"learningToken"] description];
        }
        if (fresh.length && ![fresh isEqualToString:@"(null)"]) slot[@"tk"] = fresh;

        if (!ok) {
            NSInteger f = [sess[@"fails"] integerValue] + 1;
            sess[@"fails"] = @(f);
            double cool = MIN(8.0 * f, 24.0);
            sess[@"nextAt"] = @([NSDate date].timeIntervalSince1970 + cool);
            if (f % 3 == 0 && tokens.count > 0) [tokens removeObject:slot];   // 丢掉失效的会话
            if (f > 12) sess[@"done"] = @YES;
            if (throttled && f == 1) {
                [me report:[NSString stringWithFormat:@"%@ 服务端还在忙，%.0fs 后再记", rid, cool]];
            }
            if (tokens.count == 0) [sess removeObjectForKey:@"opened"];
            return;
        }

        sess[@"fails"] = @0;
        sess[@"hits"] = @([sess[@"hits"] integerValue] + 1);
        if (!sess[@"opened"]) sess[@"opened"] = @([NSDate date].timeIntervalSince1970);

        if (needSecond) {
            sess[@"opened"] = @(0);          // 只补一次
            [me openResource:rid act:act enr:enr completion:^(NSString *tk2, NSInteger st2, id j2) {
                if (!tk2.length) return;
                [tokens addObject:[@{@"tk": tk2, @"last": @0} mutableCopy]];
                [me report:[NSString stringWithFormat:@"%@ 开第二条会话，叠加计时", [me titleForResource:rid] ?: rid]];
            }];
        }
    }];
}

#pragma mark - 一键

- (void)forceComplete {
    NSString *rid = nil, *ty = nil, *act = nil, *enr = nil, *token = nil, *sess = nil;
    BOOL isDoc = NO;
    double at = 0;
    @synchronized (self) {
        rid = _curRid; act = _curAct; enr = _curEnr; token = _curToken; sess = _curSession; at = _curAt;
        isDoc = _curIsDoc;
        ty = rid.length ? _types[rid] : nil;
    }

    // 文档/课件：走 open → submit 阶梯，不吃“视频时长”那套
    if (isDoc || CTSIsDocType(ty)) {
        [self autoCompleteDocument];
        return;
    }
    if (!token.length) { [self report:@"先点开一次课件，再点 100%"]; return; }

    double age = [NSDate date].timeIntervalSince1970 - at;   // 本会话已存活秒数
    if (age < 1) age = 1;
    // 服务端按 min(上报, 会话真实时长) 记账，所以只能报“真实已过的秒数”
    double send = MIN(age + 2, 125.0);

    [self report:[NSString stringWithFormat:@"本次可记 %@s（会话已 %.0fs，目标 120s）",
                  @((int)send), age]];

    NSDictionary *oh = nil;
    @synchronized (self) { oh = _openHeaders; }
    __weak typeof(self) ws = self;
    [self submitWithToken:token sessionId:sess resourceId:rid activityId:act enrollment:enr
                  headers:oh data:@(send) completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        id code = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"code"] : nil;
        BOOL ok = (status == 200 && (![code isKindOfClass:NSNumber.class] || [code integerValue] == 200));
        [self report:[NSString stringWithFormat:@"上报 %@s -> %@ %@", @((int)send),
                      ok ? @"已记账" : @"失败", ok ? @"" : [self brief:json]]];
        double need = 120.0 - send;
        if (ok && need > 0) {
            [self report:[NSString stringWithFormat:@"还差约 %d 秒：让课件页在前台放着，到点再点一次即可", (int)need]];
        } else if (ok) {
            [self report:@"达到 120 秒，返回列表刷新即为 100%"];
        }
    }];
}

- (void)openAndCompleteResource:(NSDictionary *)res
                     activityId:(NSString *)activityId
                       baseURL:(NSURL *)baseURL
                       headers:(NSDictionary *)headers {
    NSString *rid = [res[@"id"] description];
    if (rid.length == 0) return;
    @synchronized (self) {
        if ([_done containsObject:rid] || [_inflight containsObject:rid]) return;
        [_inflight addObject:rid];
    }

    NSString *type = [res[@"type"] description].uppercaseString;
    NSString *path = [type isEqualToString:@"VIDEO"]
        ? @"/gateway/activity/api/learn/attendance/time/open"
        : @"/gateway/activity/api/activity-resource/open-resource";
    NSString *act = activityId.length ? activityId : ({ NSString *v = nil; @synchronized (self) { v = _activityId; } v; });
    NSString *enr = ({ NSString *v = nil; @synchronized (self) { v = _enrollmentId; } v; });

    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"mode"] = @"LEARN";
    body[@"id"] = rid;
    if (act) body[@"activityId"] = act;
    if (enr) body[@"activityEnrollmentId"] = enr;

    __weak typeof(self) ws = self;
    [self postPath:path body:body baseURL:baseURL headers:headers completion:^(id json, NSInteger status) {
        __strong typeof(ws) self = ws;
        if (!self) return;
        NSDictionary *data = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"data"] : nil;
        NSString *token = [data isKindOfClass:NSDictionary.class] ? [data[@"learningToken"] description] : nil;
        if (![data isKindOfClass:NSDictionary.class] || token.length == 0) {
            @synchronized (self) { [self->_inflight removeObject:rid]; }
            [self report:[NSString stringWithFormat:@"批量 open %@ 失败：%@", rid, [self brief:json]]];
            return;
        }
        NSDictionary *resource = [data[@"resource"] isKindOfClass:NSDictionary.class] ? data[@"resource"] : nil;
        [self learnFromJSONObject:data];
        NSString *submitPath = [path containsString:@"open-resource"]
            ? @"/gateway/activity/api/activity-resource/submits-resource"
            : @"/gateway/activity/api/learn/attendance/time/submit";
        [self completeResourceWithId:rid activityId:act activityEnrollmentId:enr
                       learningToken:token resource:resource extras:data
                          submitPath:submitPath baseURL:baseURL headers:headers];
    }];
}

- (void)completeSectionResources:(NSArray *)resources
                      activityId:(NSString *)activityId
                         baseURL:(NSURL *)baseURL
                         headers:(NSDictionary *)headers {
    if (![resources isKindOfClass:NSArray.class] || resources.count == 0) return;
    [self learnFromJSONObject:resources];

    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    for (id r in resources) {
        if (![r isKindOfClass:NSDictionary.class]) continue;
        if (!CTSIsLearningType([r[@"type"] description])) continue;
        if ([r[@"id"] description].length == 0) continue;
        [targets addObject:r];
    }
    if (targets.count == 0) return;
    [self report:[NSString stringWithFormat:@"章节展开：%lu 个资源排队刷", (unsigned long)targets.count]];

    __weak typeof(self) ws = self;
    dispatch_async(_q, ^{
        __strong typeof(ws) self = ws;
        if (!self) return;
        for (NSDictionary *r in targets) {
            [self openAndCompleteResource:r activityId:activityId baseURL:baseURL headers:headers];
            [NSThread sleepForTimeInterval:0.4];
        }
    });
}

#pragma mark web-view 课件

+ (NSString *)javaScriptPayload {
    static NSString *js; static dispatch_once_t once;
    dispatch_once(&once, ^{ js = [NSString stringWithUTF8String:kCTSInjectJS]; });
    return js;
}

@end
