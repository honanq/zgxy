# CourseSkip · 郑轨学苑 学时加速（roothide 隐根 Theos 插件）

对 `郑轨学苑`（`cn.zzmetro.zgxy.v3`，uni-app / HBuilder 容器）的学时接口做运行时改写：
打开一节 → 插件立刻用拿到的 `learningToken` 替应用补报满时长 → 这一节直接 100%。
展开章节时，整章的资源排队一次性刷满。

本版本（v1.2）是**全量记录版**：装上后屏幕右上角出现一个可拖动的 `CS` 悬浮球，点开就是 App 打出去的每个学习请求（方法 / 路径 / 请求体 / 返回码 / 返回摘要），可一键复制。

## 一、逆向结论（来自 app-service.js 还原）

| 项 | 值 |
| --- | --- |
| Bundle ID | `cn.zzmetro.zgxy.v3` |
| 可执行文件 | `HBuilder`（armv7 + arm64） |
| 前端 | uni-app 3.3.11，`Pandora/apps/__UNI__A60A3E3/www/app-service.js` |
| 接口基址 | `https://learning01.zzmetro.cn:30426` |
| 鉴权头 | `X-Auth-Token: Bearer <token>` |

学习链路：

```
POST /learn/attendance/time/open    {mode:"LEARN", id, activityId, activityEnrollmentId}
  -> {code:200, data:{learningToken, resource:{content:<上次位置秒>, …}}}

POST /learn/attendance/time/submit  {mode:"LEARN", id, activityId, activityEnrollmentId,
                                     learningToken, data:<当前播放位置秒>}
```

应用只在「视频 ended / 暂停 / 返回 / 页面卸载」这四个时机发 submit，所以正常必须等视频放完。
音频、文档走 `/activity-resource/open-resource` + `/activity-resource/submits-resource`。
章节展开走 `/activity/section-detail`，返回该章资源数组（含 `files.duration`）。

## 二、实现

```
Makefile                 THEOS_PACKAGE_SCHEME = roothide
control                  deb 元信息
CourseSkip.plist         注入过滤：cn.zzmetro.zgxy.v3
Tweak.x                  NSURLProtocol 拦截 + WKWebView 注入 + 屏幕自检
SkipEngine.mm/.h         时长挖矿、补报、整章批量刷、H5 脚本（内联，无需代码生成）
.github/workflows/build.yml  macOS + roothide/theos 出 deb
```

1. `%ctor` 注册 `CTSSkipProtocol`，只拦 `/learn/attendance/time/*`、`/activity-resource/*`、
   `/activity/section-detail`、`/activity/detail`，其余请求原样放行（带 `X-CTS-Bypass` 防递归）。
2. 从任意 JSON 响应里递归挖 `{id, duration}` / `{id, files.duration}`，缓存成「资源 → 时长」。
3. `time/open` 返回 `learningToken` 后，立刻用同一套请求头发 `time/submit`，`data` 填满时长；
   并会再用「时长×3」和「合并 open 返回里的其他字段」各试一次，结果全部回显。
4. 应用自己后续的小数字上报会被抬到满时长，防止进度被覆盖回 0。
5. 章节展开时对 `VIDEO/AUDIO/ARTICLE/DOC` 逐个 `open → submit`，间隔 400ms。

## 三、构建

```bash
export THEOS=~/theos
bash -c "$(curl -fsSL https://raw.githubusercontent.com/roothide/theos/master/bin/install-theos)"
make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```

或推到 GitHub 走 `.github/workflows/build.yml`（macOS runner，产物在 Artifacts / Release）。

## 四、安装（roothide）

1. deb 装进 Sileo/Zebra；
2. **必须**用 RootHide Patcher 把 `CourseSkip.dylib` + `CourseSkip.plist` 注入 App 并重签名，
   否则 App 里根本没有 dylib，表现就是「什么都没变」；
3. 确认过滤里是 `cn.zzmetro.zgxy.v3`。

## 五、自检怎么看

| 屏幕提示 | 含义 |
| --- | --- |
| `CourseSkip v1.1 已注入 bundle: …` | 注入成功 |
| `#1 HTTP 200 code=200 …` | 补报被接受，返回列表应显示 100% |
| `code=xxx msg=…` 非 200 | 服务端拒绝，按 msg 改参数 |
| `没有拦截到任何学习接口`（45s 后） | uni.request 未走 NSURLSession，需 hook `WXResourceLoader` |
| 完全没有弹窗 | 注入没生效 |

第一次见到 `X-Auth-Token` 会复制到剪贴板，便于抓包核对。

## 六、可调参数

- `SkipEngine.mm` → `dur = @(300)`：没挖到真实时长时的兜底值；
- `completeSectionResources:` → `sleepForTimeInterval:0.4`：批量节奏，接口限流就调大；
- `CTSIsLearningType()`：要连带作业/考试一起处理就往里加类型。

## 七、限制

- 若服务端按「open 与 submit 的服务器时间差」计学时，瞬时补报只能拿到极小时长，需要改成定时循环上报；
- `learning-verification-dialog`（人脸/答题）是服务端风控，插件不处理；
- 进度若缓存在本地再上传，需让页面重新拉一次接口才会刷新。

## License

MIT


## 八、v1.3 修正

- 接口真实前缀是 `/gateway/activity/api/...`，open/submit 路径已按此修正；
- DCloud 自建 session 自带 protocolClasses，v1.2 只注册协议没有强制塞进去，所以一条都没拦住；v1.3 在 `sessionWithConfiguration:` 和 `setProtocolClasses:` 两处强制前置注入；
- 日志会打印每个请求的**请求体**，能直接看到 submits-resource 的 data 是什么。

## 九、v1.2 使用流程

1. 装上 → 右上角出现蓝色 `CS` 球（可拖动）；
2. 进培训班 → 点开那个 PDF 课件，随便翻两页；
3. 点 `CS` → `复制全部` → 把内容发出来。

日志里能直接看到 PDF 课件用的是哪个接口、`data` 字段代表"页数"还是"百分比"，
按它改 `SkipEngine.mm` 里的上报值即可。日志形如：

```
→ POST /activity-resource/open-resource  {"mode":"LEARN","id":123,…}
← 200 /activity-resource/open-resource  code=200 msg=… body={…learningToken…}
★ 捕获 learningToken（资源 123），开始补报
→ POST /learn/attendance/time/submit  {"mode":"LEARN","id":123,…,"data":…}
← 200 /learn/attendance/time/submit  code=200 msg=…
```

## 十、v2.4 · 文档（PDF / 课件）一键 100%

### 1. 先把 PDF 的真实链路钉死（来自 app-service.js 反编译）

PDF / OFFICE / ARTICLE / H5 / SCORM 这几种类型，全部跳到同一个页面
`pagesA/course/openFile`：

```js
// pagesA/course/openFile.vue（反编译自 app-service.js，模块 bb58）
onLoad(t) {
  this.id = t.id; this.activityId = t.activityId; this.activityEnrollmentId = t.activityEnrollmentId;
  this.htmlSrc = SOURCE_URL + t.src;      // 真正看文件的是嵌套 web-view
  this.loadFile();
},
loadFile() {                               // ← 唯一的"开始学习"请求
  postJson(COURSE_RESOURCE, {mode:"LEARN", id, activityId, activityEnrollmentId},
    s => { if (200 == s.code) this.learningToken = s.data.learningToken });
},
onBackPress(t) {
  if (t.from === "backbutton") {
    if ("" == this.learningToken) toast("返回过快，无法记录学习时长");
    this.timeTigger();                     // ← 只有返回时才上报
  }
},
timeTigger() {
  postJson(COURSE_RESOURCE_SUBMITS, {mode:"LEARN", id, activityId, activityEnrollmentId, learningToken});
}                                          // ← 注意：没有 data 字段
```

三个结论，直接决定了实现方式：

| 观察 | 含义 |
| --- | --- |
| `timeTigger()` 的请求体**没有 `data`** | 文档的学时不走"客户端上报秒数"那套，视频才有 `data:String(parseInt(content))` |
| 真正显示 PDF 的是 `plus.webview.create(...).loadURL(htmlSrc)` | 嵌套 web-view 里没有任何上报脚本，纯展示，拦它没用 |
| 只有 `onBackPress` 才 submit，且 `percent` 只出现在列表接口返回里 | 百分比是**服务端**按 `open-resource ↔ submits-resource` 的服务器时间差算出来的 |

所以文档的 `percent` 只有一个客户端杠杆：**open 与 submit 之间被服务端认到的时间**，
外加一个待验证的猜测：同一套 handler 也许仍然认 `data` 字段。

### 2. 实现：先阶梯，再计时

`forceComplete` 现在按类型路由（`_curIsDoc` = 上一次 open 打的是 `open-resource`）：

```
点 100%（文档）→ forceCompleteDocument
   └ 第1步 重新 open → 立刻 submit（不带 data，完全复刻 App）
   └ 第2步 重新 open → submit data=<duration 秒>（挖不到就 120）
   └ 第3步 重新 open → submit data="120"（字符串秒）
   └ 第4步 重新 open → submit data=100（数字百分比）
   └ 第5步 重新 open → submit data="100"（字符串百分比）
   └ 第6步 learningToken 若是 JWT → payload 里 *_TIME* 前移 180s，签名保持原样，再 submit
   └ 每步之后立刻回读 percent；>=99.5（或 0.995~1）即判定成功收工
   └ 六步都不行 → 自动转计时模式
点 100%（视频）→ 原来的按会话真实时长记账，逻辑不变
长按 100%      → 计时模式开/关
```

计时模式（`grindDocument`）是给"服务端只认时间差"这种情况准备的兜底：

```
open 一次拿会话 → 等 kCTSGrindStep(=8s) → submit(不带 data) → 回读 percent
  └ 未满 → 复用同一 token 再等 8s 再 submit
  └ 某个 submit 被拒（token 一次性）→ 下一轮自动重新 open
  └ 最多 kCTSGrindMaxRounds(=40) 轮，累计 ~320s
  └ 每轮都把 percent 打进日志，能画出"上报 → 百分比"的曲线
```

回读用 `section-detail`（章节展开时抓到的原样请求体），抓不到就退到
`activity/detail {id: activityId}`；两者都用递归搜索找 `id == 资源 id` 的那一层取
`percent / progress / completionRate / studyPercent`。

顺带修掉的两个坑：

- App 的接口常量里 `COURSE_RESOURCE` 带了个**尾随空格**（`"/activity-resource/open-resource "`），
  复刻请求前用 `CTSNormalizePath()` 削掉，否则 404；
- `section-detail` 的请求体挂在 `HTTPBodyStream` 上，原来只读 `HTTPBody` 会记录成空，
  现在统一走 `CTSRequestBody()`。

### 3. 用法

1. 章节列表里**点开那个 PDF**（等页面出来，右上角日志出现"文档会话已缓存"）；
2. 点绿色 `100%`：自动跑 6 步阶梯，屏幕上看每一步的 HTTP 码和回读的 percent；
3. 若日志最后是"阶梯跑完仍非 100%"→ 已经自动进计时模式，把 App 留在前台等着，
   每 8 秒一行 `第 N 轮：percent=X`，到 100 会自己停；
4. 想中途停：再长按一次 `100%`；
5. 回章节列表下拉刷新，该 PDF 应显示已完成/100%。

### 4. 日志长这样

```
★ 捕获 learningToken（资源 481203）
文档会话已缓存（PDF/课件），点绿色 100% 走文档阶梯
文档 481203（PDF）| 当前 percent=0 | 开始 6 步阶梯
POST /gateway/activity/api/activity-resource/open-resource -> 200 {code:200,…}
第 1 步「不带 data（复刻 App 原样）」→ HTTP 200 code=200 msg=null
POST /gateway/activity/api/activity/section-detail -> 200 {code:200,…}
回读 percent=0（section-detail）
…
第 4 步「data=100（数字百分比）」→ HTTP 200 code=200 msg=null
回读 percent=100（section-detail）
已 100%：返回章节列表刷新即可看到完成
```

哪一步让 `percent` 从 0 跳到 100，日志里一眼就能看出来；
把那一步的载荷固化进 `forceCompleteDocument` 的 `steps` 数组即可，前面多余的直接删。

### 5. 可调

| 位置 | 变量 | 作用 |
| --- | --- | --- |
| `SkipEngine.mm` | `kCTSGrindStep` | 计时模式每轮等几秒（默认 8） |
| `SkipEngine.mm` | `kCTSGrindMaxRounds` | 计时模式最多几轮（默认 40） |
| `SkipEngine.mm` | `forceCompleteDocument` 里的 `steps` | 阶梯步骤，删掉无效的、把有效的放第一位 |
| `SkipEngine.mm` | `CTSIsDocType()` | 哪些 type 归到文档分支 |
| `Tweak.x` | `doForce` 的 3 秒节流 | 连点保护 |

### 6. 无编译器时的自检

```bash
node tools/check.js
# ✓ Tweak.x / SkipEngine.mm / SkipEngine.h 括号配平
# ✓ 头文件声明的方法全部有实现
```

`tools/check.js` 会抹掉注释和字符串后做括号配平、核对 `@interface/@implementation/@end`、
比对 `.h` 声明与 `.mm` 实现、并检查关键路径串，是用来替代 `make` 的最小平替。

## 十一、v2.5 · 按真实日志改写（token 时间字段 + 限流退避）

### 1. 真机日志给出的三条硬情报

**(a) `learningToken` 不是不透明串，是 HS512 JWT，payload 里全是服务端记账用的时间字段：**

```json
{
  "sub": "<learningSessionId>",
  "TOKEN_SESSION_TOTAL_TIME_KEY": "0",
  "TOKEN_ACTIVITY_ID_KEY": "1540323199564926977",
  "TOKEN_TOTAL_TIME_KEY": "0",
  "TOKEN_LAST_TRACK_TIME_KEY": "1796810881200",
  "TOKEN_MODE_KEY": "LEARN",
  "TOKEN_ENROLLMENT_ID_KEY": "1580273289478672384",
  "TOKEN_START_TIME_KEY": "1796810881200",
  "TOKEN_USER_ID_KEY": "841370637850251264",
  "TOKEN_RESOURCE_ID_KEY": "...",
  "jti": "<uuid>",
  "exp": 1796854097
}
```

`LAST_TRACK_TIME` 与 `START_TIME` 开 session 时相等，都是签发时刻（毫秒）。
也就是说：**客户端拿到的 token 自带"这次会话从什么时候开始、上次记到哪"**，
服务端八成就是拿这两个值算本次该记多少秒。v2.4 里那个只挪"≥1e12 且键名含 TIME"的
`shiftJWT` 抓错了对象——真正的字段名是 `TOKEN_*_TIME_KEY`，而且 `TOTAL_TIME` 是字符串 `"0"`。

**(b) `percent` 只落在 1/60 的格子上：**

| 实测值 | 分数 |
| --- | --- |
| 11.67 | 7/60 |
| 58.33 | 35/60 |
| 75 | 45/60 |

说明服务端是 `已学 / 应学`，应学被切成 60 份（若应学是 7200s，一份 = 120s）。
一次成功 submit 顶多推几格，靠连发是刷不动的。

**(c) 连发必撞限流：** 每步都回
`code=500 msg=业务繁忙，请稍后操作 #2130605386278051841`，
只有"安静"之后的第一次 submit 才回 200。v2.4 那种 9 步连发等于把九发子弹打在一堵墙上。

### 2. v2.5 改了什么

| 改动 | 说明 |
| --- | --- |
| 读出 token 字段 | `jwtFields:` + `logTokenFields:label:`，点 100% 时先把 START/LAST/TOTAL 打进日志 |
| 重写伪造 | `forgeLearningToken:deltaSeconds:alsoTotal:` 精确命中 `TOKEN_START_TIME_KEY` / `TOKEN_LAST_TRACK_TIME_KEY`，可选把 `TOKEN_TOTAL_TIME_KEY`、`TOKEN_SESSION_TOTAL_TIME_KEY` 直接写成目标秒数（原来是字符串就写字符串），签名保持原样 |
| 阶梯换成有间隔的 | 6 步，每步：open → (改 token) → **等足间隔** → submit → 回读 percent |
| 限流退避 | 识别 `业务繁忙/稍后/频繁`（含 HTTP 429），退避 20s → 40s → 60s（上限 90s），同一步最多重试 3 次后跳过 |
| 最小提交间隔 | `kCTSSubmitGap = 10s`：两次 submit 至少隔 10 秒 |
| 防自撞 | `_docRunning` 护栏：阶梯/计时在跑时再点 100% 只提示，不会再起一条并行流水 |
| 计时模式放慢 | `kCTSGrindStep` 8s → **30s**，轮数 40 → 20（累计 600s） |

阶梯顺序（越可能成功越靠前）：

```
1 原生提交（无 data，复刻 App）
2 token START/LAST 回拨 7200s          ← 若服务端只信 token，这一发就该直接满
3 token 回拨 7200s + 累计字段写 7200s   ← 若服务端吃 TOTAL_TIME
4 token START/LAST 回拨 3600s
5 token START/LAST 回拨 600s           ← 若服务端对单次上报有上限（比如 10 分钟）
6 token 回拨 7200s + data=100
```

### 3. 下一次点 100% 该看到什么

```
文档 1540323295618584576（PDF）当前 percent=11.67
当前 token：TOKEN_ACTIVITY_ID_KEY=1540323199564926977 | TOKEN_ENROLLMENT_ID_KEY=… |
            TOKEN_LAST_TRACK_TIME_KEY=1796810901612 | TOKEN_MODE_KEY=LEARN |
            TOKEN_RESOURCE_ID_KEY=… | TOKEN_SESSION_TOTAL_TIME_KEY=0 |
            TOKEN_START_TIME_KEY=1796810901612 | TOKEN_TOTAL_TIME_KEY=0
第 1 步「原生提交（无 data，复刻 App）」→ HTTP 200 code=200 msg=请求成功
回读 percent=11.67（section-detail）
第 2 步：token 已改（START/LAST 回拨 7200s）
第 2 步「token START/LAST 回拨 7200s」→ HTTP 200 code=200
回读 percent=100（section-detail）        ← 命中的话到此结束
```

若第 2 步回 500 且 msg 不是"业务繁忙"，多半是服务端校验了 HS512 签名 —— 那就只能靠
第 6 步的 data 或计时模式；日志里每一步的 percent 差值就是唯一判据。

### 4. 判读表

| 现象 | 含义 | 下一步 |
| --- | --- | --- |
| 某步后 percent 直接 100 | 该步载荷有效 | 把那一步提到 `attempts` 首位，删掉其余 |
| 每步都 `code=200` 但 percent 只涨 1~2 格 | 服务端按真实时间差记账，且单次有上限 | 用计时模式，把 `kCTSGrindStep` 调到上限附近（如 600s 就先试 60s） |
| 一直 `业务繁忙` | 间隔还不够，或被按资源/用户限频 | 调大 `kCTSSubmitGap`、`noteThrottle` 的基数 |
| `percent` 卡在某个值不动 | 该资源有别的完成条件（人脸/答题/须打开文件） | 查 `learning-verification-dialog` |
| 回读 `percent` 一直"没找到该资源" | 章节请求没抓到 | 回列表重新展开章节，再点 100% |

## 十二、v2.6 · 改为劫持「App 自己那次上报」

### 1. 第二次真机日志给出的判据

| 观察 | 结论 |
| --- | --- |
| 我们**新开**会话后 3 秒就 submit，仍然 `code=500 业务繁忙` | 限流不看时间间隔，看**是谁的 session**：服务端只接受自己为这次打开签的那一个，我们另开的会话不被认 |
| App 返回页面时自己发的那次 `submits-resource` 用的是它自己的 token（`LAST_TRACK=…86007`，与它那次 open 同源） | 真正被记账的是**这一次** |
| `当前 percent=未知` 出现在点击瞬间 | 正常：`section-detail` 的返回比点击晚，`percent` 还没来得及挖到 |
| `TOKEN_ACTIVITY_ID_KEY` / `TOKEN_ENROLLMENT_ID_KEY` 没打进日志 | 是 `logTokenFields:` 只筛 TIME/MODE/RESOURCE 三类键，不是 token 里没有 |

所以 v2.5「另开会话猛发」这条路，从协议上就走不通。**唯一合法的通道是 App 自己在返回时发的那一次请求。**

### 2. v2.6 的做法：不动请求时机，只换账本

```
点 100%
└ armSubmitHijack:7200          → 武装 5 分钟窗口
└ 阶梯（少量、带间隔）：
1 新 open + 回拨 7200s
2 新 open + 回拨 7200s + 累计字段写 7200s
3 复用 App 会话 token + 原样提交
4 新 open + 原样提交（基线）
5 新 open + 回拨 600s
└ 每一步 → 回读 percent → 满就收工
└ 都不中 → 转「观察模式」
按「返回」离开 PDF 页
└ App 自己发 submits-resource
└ CTSFixSubmitRequest 把 body 里的 learningToken 换成回拨版（签名原样）
└ 日志打「劫持命中第 N 次」
观察模式（长按开关）
└ 每 20s 读一次 percent，每 4 轮补一次武装
└ 15 轮 / ≈5 分钟
```

关键代码路径：

- `Tweak.x` → `CTSFixSubmitRequest()`：先劫持 token，再处理视频的 `data` 抬起；
- `SkipEngine.mm` → `forgeLearningToken:deltaSeconds:alsoTotal:`：只改
`TOKEN_START_TIME_KEY`、`TOKEN_LAST_TRACK_TIME_KEY`（毫秒），选做
`TOKEN_TOTAL_TIME_KEY`、`TOKEN_SESSION_TOTAL_TIME_KEY`，`alg`/`sig` 原封不动；
- `hijackTokenForSubmit:`：5 分钟内每次返回都命中，命中次数写日志。

### 3. 新流程（三步）

1. 点开 PDF，等日志出现「文档会话已缓存」；
2. 点绿色 `100%`——它会打印「已武装劫持」并开始跑 5 步阶梯；
3. **按返回**离开 PDF 页 → 日志出现 `劫持命中第 1 次` → 回列表下拉刷新。

若想再加一把：**再点开 PDF、再返回**，每次返回都会命中一次（窗口内）。

### 4. 判读表（v2.6）

| 日志 | 含义 | 下一步 |
| --- | --- | --- |
| `劫持命中第 1 次` + `回读 percent=100` | 服务端不验签，账本可改 | 收工，把阶梯删到只剩这一步 |
| `劫持命中` 但回读仍老数字 | 服务端验签或另有校验（如 `jti` 校验） | 走观察模式；或改劫持 `data` 字段而不是 token |
| 阶梯全是 `业务繁忙` | 我们开的会话一律不认 | 只看劫持那条路，别浪费请求 |
| `回读失败：没找到该资源` | 章节请求没抓到 | 回列表重新展开章节再点 |

### 5. 已知边界

- 劫持只改 payload，不改签名：服务端若用 HS512 密钥验签，会直接拒绝——日志里会看到非「业务繁忙」的 500/401；
- `exp` 保持原值（约 12 小时后过期），未改；
- 观察模式每轮只读一次 `section-detail`，比 v2.5 的 30s 定时 submit 温和，不会自己制造限流。

### 6. v2.6 的 A/B：第 2 次返回自动加 data

为了在**一次编译**里同时验证两个假设，劫持带了个自增开关：

| 第几次命中 | 送出去的 body |
| --- | --- |
| 第 1 次（点 100% 后第一次返回） | 只换 token，`data` 保持没有（复刻 App 原样） |
| 第 2 次及以后（再点开 PDF 再返回） | token 换成回拨版 **且** 塞 `data:7200` |
| 第 3 次起 | 同上，仍然 token + data |

实现是 `hijackShouldInjectData`（`_hijackHits >= 2`）+ `Tweak.x` 里的
`if (!d[@"data"] && ...) d[@"data"] = @(7200);`。这样日志里两次返回的结果一对比就知道：
是"改账本"够用，还是"账本 + 显式时长"才行，还是两者都不行。

## 十三、v2.7 · 点一下就发，不等

### 1. v2.6 错在哪

v2.6 的阶梯第一步还是「自己 open 一个新会话」再 submit —— 服务端只认它为"打开这个资源"时
签的那一个 session，我们新开的必被 `业务繁忙` 打回，然后就傻等 20s 退避。
而真正被接受的那一发（App 返回时自己发的），它的 token **在点开 PDF 的瞬间就已经落在我们手里了**。

所以根本不需要等返回、也不需要重新 open：**拿 App 的 token 直接打一次 submits-resource 就行**，
请求形状和 App 自己发的一模一样，区别只在 `learningToken` 里的时间和 `data`。

### 2. v2.7 的执行序列（点一下，约 3~10 秒走完）

```
点 100%
└ 读 percent（基线）+ 打印 App token 的 START/LAST/TOTAL
└ 顺带武装劫持（万一你按返回，App 那发也会被换成回拨版 + data）
└ 六发，每发间隔 1s，全部复用 App 的 token，不 open：
1 App token + 回拨 7200s
2 App token + 回拨 7200s + data=7200
3 App token + data=7200
4 App token + 回拨 600s
5 App token + data=100
6 App token + 原样（基线）
└ 每发之后回读 percent；满 → 停
└ 都不中 → 观察模式（长按开关）
└ 被"业务繁忙"打回 —— 不重试、不退避，直接换下一姿势
```

关键改动：

| 项 | v2.6 | v2.7 |
| --- | --- | --- |
| 第一步 | 新 open | **复用 App token，零 open** |
| 每步间隔 | 10s / 20s 退避 | **1s** |
| 撞限流 | 等 20~90s 重试 | 立刻换下一姿势 |
| 重复点击 | 提示"已在跑" | **重新开一轮**（代次 +1，老回调作废） |
| 提交响应 | 看不见 | `←(submit) 200 code=200 …` 直接打在日志里 |
| 劫持 | 第 2 次才带 data | 第 1 次就带 data=7200 |

### 3. 这次只要看一行

```
←(submit) 200 code=200 msg=请求成功
回读 percent=100（section-detail）
```

`←(submit)` 的 code 是判断"这一发到底记不记账"的唯一依据：

| `←(submit)` | 含义 |
| --- | --- |
| `200 code=200` + percent 上去 | 就是这一发，收工 |
| `200 code=200` + percent 不动 | 服务端收下了但没认这个时长 —— 换 data 那一发 |
| `200 code=500 业务繁忙` | 这个 token 被服务端判为"还有一笔在处理"，换下一姿势即可 |
| `401 / 500` 且 msg 提到 token/签名 | 签名被验了，回拨路线死，只能靠 data 或真实计时 |

## 十四、v2.8 · 唯一被接受的那一发，排第一

### 1. 第三次日志里唯一的一条成功记录

```
第 3 步「复用 App 会话 token + 原样提交」→ HTTP 200 code=200 msg=请求成功
→(session) POST .../training/section-detail ...
回读 percent=100（section-detail）
已 100%：返回章节列表刷新即可看到完成
```

同一轮里其余全部是 `code=500 业务繁忙`，它们有个共同点：**都是我们自己 open 出来的新会话**。
结论钉死：

| 请求来源 | 结果 |
| --- | --- |
| 我们自己 `open-resource` 开的新会话 + submit | 一律 `业务繁忙` |
| **App 自己打开 PDF 时拿到的 token + submit** | `200 请求成功`，且 percent 到 100 |

而 v2.6/v2.7 的阶梯把这条放在第 3 位，前面两发要各撞两次限流、退避 20s→40s→60s→90s，
所以体感就是"点了完全不动，一直在限流中"。这是我的排序错误：**唯一会成功的请求，排在两分钟之后。**

### 2. v2.8 的执行序列

```
点 100%
 ├ 取基线：先读一次真实 percent（不再用缓存，可能是"未知"）
 ├ 打印 App token 的时间字段
 └ 五发，全部复用 App 的 token，间隔 1 秒，不等待、不重试：
     1 App token + 回拨 7200s          ← 唯一没测过的组合（旧会话 + 改账本）
     2 App token + 回拨 7200s + data=7200
     3 App token + data=7200
     4 App token + 原样                 ← 日志里已证实会 200
     5 App token + data=100
   每发之后立刻回读 percent，并打印「基线 X，变化 +Y」
   满 → 停；不满 → 五发发完了事，不再挂观察模式
```

三条硬约束：

- **不 open**：新会话必被拒，一发都不发；
- **不等待**：撞 `业务繁忙` 直接换下一发（0.8s），没有任何退避；
- **不重试**：同一姿势重试在日志里从未成功过。

顺带把点击节流从 3s 降到 1.2s，连点不再刷屏"3 秒内重复点击"。

### 3. 这次日志会长这样（全部在 10 秒内）

```
基线 percent=80.83（section-detail）
第 1 步「App token + 回拨 7200s」→ HTTP 200 code=200 msg=请求成功
percent=100（基线 80.83，变化 +19.17）
已 100%：返回章节列表刷新即可看到完成
```

或者：

```
第 1 步「App token + 回拨 7200s」→ HTTP 200 code=500 msg=业务繁忙
第 1 步被拒（业务繁忙），换下一发
percent=80.83（基线 80.83，变化 +0.00）
第 2 步「App token + 回拨 7200s + data=7200」→ HTTP 200 code=200
percent=100（基线 80.83，变化 +19.17）
```

`变化 +Y` 这一行是唯一判据：
- `+0.00` → 这一发被接受了但没认时长；
- `+X` → 认了 X 个百分点，看是哪个载荷，就把它固定下来。

## 十五、v2.9 · 认输：服务端只认真实秒数，那就自动替它记满

### 1. v2.8 真机日志的判决书

```
第 1 步「App token + 回拨 7200s」          → code=500 业务繁忙
第 2 步「App token + 回拨 7200s + data=7200」→ code=500 业务繁忙
第 3 步「App token + data=7200」            → code=200 请求成功 → percent 75.00 → 80.00（+5.00）
第 4 步「App token + 原样」                 → code=200 请求成功 → percent 94.17 → 100（+5.83）
```

三条结论，任何一条都足以推翻前面所有"伪造"设想：

| 载荷 | 结果 |
| --- | --- |
| 改过 token 的（START/LAST 回拨） | **一律 `业务繁忙`** → 服务端验签，账本改不动 |
| `data=7200` | 200，但只记 `+5.00%` → **`data` 被完全忽略** |
| 原样（不带 data） | 200，记 `+5.83%` → 记的是**距上次记账的真实秒数** |

而且 `94.17 + 5.83 = 100`，`75 + 5.00 = 80`，反推：

> **每份 PDF 的学时需求 = 120 秒；一次提交最多记「距上次提交的真实秒数」。**

这也是为什么你手动翻几下、隔一会儿再看，percent 会自己涨——涨的就是真实停留时间。

### 2. 所以 v2.9 做什么

不再尝试骗过服务器，而是**把这 120 秒变成全自动、并且全章节并行**：

```
点 100%（当前这份文档）
└ 立刻用 App 的 token 记第一笔
└ 之后每 6 秒记一笔（用同一会话，不复 open、不触发业务繁忙）
└ 每 3 轮回读一次 percent，满 100 自动停
└ 约 2 分钟，期间可以退出 PDF 页、切到别的页面

长按 100%（整章批量）
└ 把章节里所有还没满的「文档类」资源各开一条会话
└ 同一条时间线上并行跑，十几份 PDF 一起走
└ 再长按一次停
```

关键实现（`SkipEngine.mm`）：

- `autoCompleteDocument` / `autoCompleteSection` / `autoTick` / `autoSubmitSession`
- 每个资源一条 `NSMutableDictionary` 会话（`rid / act / enr / token / done / fails`），
`autoTick` 每 6 秒遍历一次，各自用**自己的 token** 提交，互不干扰；
- 提交被拒（`业务繁忙`）就把失败计数 +1，累计 3 次丢 token 重新 open，10 次放弃该资源；
- token 失效自动重开；`percent` 到 100 立刻把该资源标记 done；
- 40 轮（≈4 分钟）兜底停止，避免无意义地空转。

顺带删掉的东西：token 劫持、九发阶梯、观察模式、退避等待——全部被日志证伪，留着只会制造噪音和误判。

### 3. 为什么这次能成

前八版都在试图"让服务端一次认账 7200 秒"，而它每次都只肯认真实过去的那几秒。
现在改成顺着它的规则走：**它要 120 秒，就给它 120 秒，只不过由插件替你数，而且同时数十几份。**

用户要做的：展开章节 → 长按 `100%` → 去干别的 → 两分钟后回来，整章变绿。

## 十六、v2.9.1 · 编译错误修复

第一次真机编译（macOS + theos，`-Werror` 全开）报了两个错，都属于"删代码留下的尸体"：

```
SkipEngine.mm:93: error: unused variable 'kCTSGrindStep' [-Werror,-Wunused-const-variable]
SkipEngine.mm:94: error: unused variable 'kCTSGrindMaxRounds' [-Werror,-Wunused-const-variable]
```

| 问题 | 原因 | 修法 |
| --- | --- | --- |
| `kCTSGrindStep` / `kCTSGrindMaxRounds` 未使用 | v2.9 删掉观察模式后这两个常量成了孤儿，`-Wunused-const-variable` 在 `-Werror` 下直接变成错误 | 换成自动续学真正在用的 `kCTSAutoGap = 6.0`、`kCTSAutoMaxTicks = 40`，并在 `startAutoIfNeeded` / `autoTick` 里引用 |
| `- (void)runDocLadder:…`、`grindTick:`、`runDocAttempts:…`、`fireDocAttempt:…`、`docGenAlive:`、`finishDocRun` 只声明没实现 | 类扩展里的旧声明没跟着删，会触发 `-Wincomplete-implementation` | 全部删除 |

顺手修掉 Tweak.x 的弃用警告：

```
Tweak.x:609: warning: 'keyWindow' is deprecated: first deprecated in iOS 13.0
```

改成场景安全的取窗函数（不再碰 `UIApplication.keyWindow`）：

```objc
static UIWindow *CTSFrontWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        if (ws.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ws.windows) if (w.isKeyWindow) return w;
        for (UIWindow *w in ws.windows) if (w.rootViewController) return w;
    }
    return nil;
}
```

### 防复发：`tools/check.js` 增加两条检查

这两类错误（未使用常量、只声明不实现）在没有编译器时完全看不出来，所以补进了自检：

```
✓ SkipEngine.mm 声明 20 个方法全部有实现
```

- 解析 `.mm` 里所有 `- (...)` / `+ (...)` 声明与定义，比对选择器，列出"声明了但没有 `{`"的方法
  （就是这次的 `-Wincomplete-implementation`）；
- 静态函数引用计数：`grep -c` 到 1 说明只有定义没有调用（就是这次的 `-Wunused-function` 同类问题）。

现在 `node tools/check.js` 的输出：

```
✓ Tweak.x        括号配平（646 行）
✓ SkipEngine.mm  括号配平（1252 行）
✓ SkipEngine.h   括号配平（92 行）
✓ 头文件 17 个方法全部有实现
✓ SkipEngine.mm 声明 20 个方法全部有实现
全部通过
```

## 十七、v3.0 · 有反馈了：球 + 状态条，日志窗删掉

### 1. 这一版解决什么

之前的毛病是"点了不知道有没有在跑"：日志窗要手动点开看，屏幕上什么反馈都没有。
v3.0 把日志窗整个删掉，换成 **100% 球 + 球下一行常驻状态**。

```
┌──────┐
│ 100%·3│   ← 球：数字是在续学的份数（没跑时就是 100%）
└──────┘
┌──────────────┐
│ 续学中 3 份｜… │   ← 状态条：引擎最近一句话，1 秒刷新一次
└──────────────┘
```

### 2. 交互

| 操作 | 行为 | 反馈 |
| --- | --- | --- |
| 点 `100%`（文档页） | 当前这份开始自动续学 | 球变 `100%·1`，状态条「已开始续学（1 份）｜可返回列表」 |
| 点 `100%`（再点） | 只刷新进度，不重复开 | 状态条「续学中 1 份，正在刷新进度」 |
| 点 `100%`（列表页） | 全章批量续学 + 刷新进度 | 状态条「全章续学已开（N 份）」 |
| 长按 | 没在跑 = 全章批量；在跑 = 停 | 对应状态行 |
| 续学完成 | 自动刷新一次进度 | 状态条「本节进度 X/Y 已完成」 |
| 失败 | — | 状态条显示引擎原话，例如「先点开一次文档，再点 100%」 |

所以现在不需要看日志：**球上的数字就是"是不是在自动学"，状态条就是进度和原因。**

### 3. 顺手改的两处节奏

真机日志里看到同一个资源连续 `业务繁忙`，是因为每 8 秒一撞：

| 项 | 之前 | 现在 |
| --- | --- | --- |
| 全局节拍 | 6s | **8s**（`kCTSAutoGap`） |
| 被拒之后 | 下一轮照样撞 | **每份资源各自退避 15s → 30s → 45s**（`nextAt`） |
| 全部完成 | 只报一句 | 报完再自动 `refreshProgress` 一次 |

### 4. 列表页"一键刷新进度"

`refreshProgress` 复用抓到的 `section-detail` 请求体重发一次，递归统计
"同时带 `id` 和 `percent` 的那一层"，回报 `本节进度 X/Y 已完成`。
没有章节请求时退回 `activity/detail {id: activityId}`。

### 5. 删掉的东西

- `CTSLogVC`、日志窗、`CS` 悬浮球、`openLog`、`CTSFrontWindow`（改完没人用了，`-Wunused-function` 会挂，一起删）；
- 日志仍然写进 `NSLog`，需要抓日志时用 `idevicesyslog | grep CourseSkip`。

### 6. 补一个流程细节：边续学边切下一份

用户实际动作是"点开 A → 点 100% → 返回 → 点开 B → 点 100% → …"。
如果这时 `_autoRunning` 已经是 YES，原来的逻辑会走"只刷新进度"分支，**B 根本进不了队列**。

现在加了 `isCurrentDocumentActive`，点击分支变成：

```
autoRunning == YES
  ├ 当前这份还没在队列里 → autoCompleteDocument（追加），状态条「已加进队列（N 份）」
  └ 已在队列里           → refreshProgress，状态条「续学中 N 份，正在刷新进度」
autoRunning == NO
  ├ 有打开的文档 → autoCompleteDocument，状态条「已开始续学（1 份）｜可返回列表」
  └ 没有         → autoCompleteSection + refreshProgress
```

所以正确用法就是：**一份一份点过去，每点一次球上的数字 +1**，最后回列表点一下看
「本节进度 X/Y 已完成」。全程不用等，也不用管日志。

## 十八、v3.1 · 无痕模式：双指长按唤出扁平面板

### 1. 为什么换成面板

v3.0 的常显球 + 状态条有三个毛病：挡内容、丑、看不出"每一份"到底到哪了。
v3.1 变成：**进 App 什么都不显示**，需要时用双指长按唤出。

```
双指长按（0.7s）→ 面板出现；再双指长按 / 点「关闭」/ 点暗色处 → 收起
```

### 2. 面板长什么样（扁平）

```
┌────────────────────────────────────┐
│ 学时加速                     关闭  │
│ 已完成 1/6 · 续学中 2 · 2.5.1 已100%│
├────────────────────────────────────┤
│ 1. 2.5.1动态调试              47.5% │
│   [PDF] ━━━━━━━━━━━━━━━━━━━━────── │
│ 2. 2.3.7行程开关更换作业     100.0% │
│   [PDF] ━━━━━━━━━━━━━━━━━━━━━━━━━━ │
│ 3. 2.3.8空气开关更换作业       0.0% │
│   [PDF] ──────────────────────────  │
├────────────────────────────────────┤
│  [全章续学]   [刷新进度]   [停止]   │
└────────────────────────────────────┘
```

- 每行：序号 + 资源标题（挖自 `resourceTitle`）、类型 chip、右侧百分比；
- 进度条 4pt 扁平条：灰=未开始、蓝=续学中、绿=已完成；
- 顶部一行汇总：`已完成 X/Y · 续学中 N` + 引擎最近一句话；
- 点某一行 = 单独给这份开续学；点「全章续学」= 全批；「停止」= 全停；
- 面板每秒自刷，进度条和数字是活的。

### 3. 技术要点

| 项 | 做法 |
| --- | --- |
| 手势不干扰 App | 把 `UILongPressGestureRecognizer`（`numberOfTouchesRequired = 2`，0.7s，`cancelsTouchesInView = NO`）挂到**当前主窗口的 rootView** 上，单指操作完全不受影响 |
| 窗口切换后还在 | 2 秒一次的 watchdog 调 `CTSInstallGesture()`，用关联对象打标记，换窗口自动补挂 |
| 面板数据 | 引擎新增 `progressSnapshot`：`@[{id,title,type,percent,running,full}]`，1 秒刷一次 |
| 标题来源 | `learnFromJSONObject` 里多挖一个 `resourceTitle / title / name`，存 `_titles` |
| 单个续学 | 新增 `autoCompleteResource:`，从候选里取 `act/enr`；如果就是当前打开那份，直接复用它的 token，省一次 open |

### 4. 一句话用法

展开章节 → 双指长按 → 面板里逐条看进度 → 点「全章续学」→ 收起面板干别的 →
回来再双指长按看一眼，绿条就是已经满 100% 的份数。

## 十九、v3.2 · 面板两处真机 bug

### 1. 面板跑到左上角

原因：给 `sheet` 设了 `translatesAutoresizingMaskIntoConstraints = NO`，却只给了内部约束、
没有给"它自己"的定位约束 —— Auto Layout 直接把手写的 frame 丢掉，原点回到 (0,0)。

修法：整块面板改成**纯 frame 布局**，在 `viewDidLayoutSubviews` 里按当前窗口尺寸算：

```objc
CGRect b = self.view.bounds;
CGFloat W = MIN(b.size.width - 28, 420);
CGFloat H = MIN(b.size.height - 150, 560);
self.sheet.frame = CGRectMake((b.size.width - W) / 2, (b.size.height - H) / 2, W, H);
// 标题 / 副标题 / 分隔线 / 表格 / 三个按钮 全部按 W、H 算
```

行单元格也一样：`CTSRowCell` 自己 `layoutSubviews` 用 frame 摆，彻底不碰约束。

### 2. 面板挡住 App，点不进文档

原因：面板是一个全屏 `UIWindow`，整个屏幕都归它接收触摸，所以卡片外面也点不动。

修法：换成**穿透窗口** `CTSPassWindow`：

```objc
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    UIView *card = self.cardView;                       // 卡片本体
    if (!card) return nil;
    CGPoint p = [card convertPoint:point fromView:self];
    if (!CGRectContainsPoint(card.bounds, p)) return nil;   // 卡片外 → 放行给下层 App
    return hit;
}
```

- 卡片外：触摸穿透到 App，**可以正常点进文档、滑动列表**；
- 卡片内：按钮、表格照常响应；
- 同时去掉了全屏暗色遮罩（它本来也只是视觉），面板变成浮在内容上的卡片；
- 底部「关闭」、或再双指长按，收起面板。

### 3. 顺带修的：面板里没有条目

之前面板总显示"展开一次章节"，原因是 **uni-app 的 JSON 是在 JS 里 `JSON.parse` 的，
根本不过 `NSJSONSerialization`**，我们的挖掘器看不到那些响应。

现在 `refreshProgress` 拿到自己的 `section-detail` 响应后，第一件事就是
`[self learnFromJSONObject:json]`，把 `id / type / resourceTitle / percent` 全部挖下来，
面板随即就有条目、有标题、有进度。挖掘条件也放宽了：只要带 `percent` 就算一条资源。

所以现在的流程是：双指长按 → 面板自动拉一次本节进度 → 逐条显示。

## 二十、v3.3 · 小球 + 可拖动的面板

### 1. 新的交互链（完全按需求重排）

```
双指双击          → 右下角冒出一个 46pt 绿色小球「学」（位置会记住）
点小球            → 打开面板；再点一次 → 关面板
长按小球拖动      → 把球挪到顺手的地方（松手即记住坐标）
长按面板顶部拖动  → 整块面板跟着走（带边界夹紧）
双指长按          → 全部收起：面板 + 小球，回到"进 App 什么都没有"
```

之前"面板挡住后面、看不见也点不到"的两个原因一起解决了：

| 问题 | 处理 |
| --- | --- |
| 面板不能移动 | 顶部 64pt 是拖动区，`UILongPressGestureRecognizer`(0.15s) + `translationInView:` 移动 `sheet`，并夹在屏幕内 |
| 面板挡住 App | 面板窗口是 `CTSPassWindow`：`hitTest` 里凡是落在卡片外的点一律返回 `nil`，触摸穿透到下层 |
| 小球挡 App | 小球窗口更小（46×46），同样走穿透窗口，只有球身上接收点击 |

### 2. 拖动为什么不会抖

小球本身就在被拖的窗口里，用 `translationInView:` 会因为"参照物自己在动"而跳。
改成绝对坐标：

```objc
// began: 记下手指落在球内哪一点
gCTSBallGrab = [g locationInView:win];
// changed: 绝对手指位置 - 抓取偏移 = 窗口新原点
CGPoint p = [g locationInView:win];
absPoint = CGPointMake(win.frame.origin.x + p.x, win.frame.origin.y + p.y);
f.origin = CGPointMake(absPoint.x - gCTSBallGrab.x, absPoint.y - gCTSBallGrab.y);
```

面板是在全屏窗口里移动子视图，参照物稳定，直接用 `translationInView:self.view` 就行。

### 3. 小球的初始位置与记忆

- 首次出现：右侧、屏幕高度 42% 处；
- 拖动结束写 `NSUserDefaults[@"cts_ball_pos"]`，下次进来原样出现；
- 读回时按当前屏幕尺寸夹一遍，换机型/横竖屏不会跑到屏幕外。

### 4. 面板仍然每秒自刷

面板关闭只是 `hidden = YES`，1 秒计时器不销毁；再打开时 `startTick` 重启并立刻
`refreshProgress`，所以重新呼出面板就能看到最新进度。

## 二十一、v3.4 · 每份单独「开始学习」，多份并行

### 1. 为什么之前"有的进不了后台学习"

`autoCompleteSection` 里用白名单过滤：

```objc
if (!CTSIsDocType(ty)) continue;      // ← 问题在这
```

白名单只认 `PDF/OFFICE/ARTICLE/H5/...`，而我们挖不到 `type` 的条目会被写成 `"RES"`，
于是被整条跳过 —— 表现就是"点了全章，有些根本没开始"。

改成**只排除视频/音频**（它们走 `time/open` + `time/submit`，另一套接口）：

```objc
if ([ty isEqualToString:@"VIDEO"] || [ty isEqualToString:@"AUDIO"]) continue;
```

### 2. 现在的主用法：一份一份点

```
点开 PDF（App 会打 open-resource，我们顺手把 token 扣下来）
→ 双指双击唤球 → 点球开面板
→ 那一行右侧点「开始学习」
   ├ 立刻用刚拿到的 token 记第一笔（这一发通常直接 200）
   ├ 之后每 8 秒替它记一笔，直到 100%
   └ 行内状态变成「学习中」，右上角数字实时涨
→ 返回列表，点开下一个 PDF，再点它的「开始学习」
   └ 这是**另一条会话**，和自己的 token、自己的冷却，两条并行跑
→ 面板里现在两行都是「学习中」，各自涨各自的
→ 满了自动变「已完成」
```

每行三个状态：

| 按钮 | 含义 | 再点 |
| --- | --- | --- |
| `开始学习`（绿） | 未开始 | 加入续学 |
| `停止`（蓝） | 学习中 | 停掉这一份（不影响其它份） |
| `已完成`（灰、不可点） | 已 100% | — |

另外：**你刚打开的那份，会立刻登记到面板里**（`cacheSessionOnly` 里顺手加候选），
不用等下一次章节刷新才出现。

### 3. 并行是怎么做到的

`_autoSessions` 里每个元素是一份独立的会话字典：

```objc
{rid, act, enr, token, done, fails, nextAt}
```

`autoTick` 每 8 秒遍历一次，**各自用自己的 token、各自的冷却**提交；
某一份被拒只影响它自己（15s→30s→45s 退避），其它份照常。

进度刷新也合并了：每 2 轮（约 16 秒）调一次 `refreshProgress`，
一次 `section-detail` 就把整章所有条目的 `percent` 都更新，不用每份单独查。

### 4. 一个实话

服务端按**真实秒数**记账（每份 120 秒），所以多份并行并不缩短单份的 2 分钟，
但它是真并行：**你在列表页待着，十几份一起走**，不用一份一份守 2 分钟。

另外 App 被切到后台后 iOS 会挂起我们的定时器，回来时补记的那一笔会把挂起期间的时间
一起记上（服务端认的是"距上次记账的真实秒数"），所以别急着杀 App。

## 二十二、v3.5 · 为什么"看着还是一份一份学"

### 1. 现象

点了好几份「开始学习」，面板上都是「学习中」，但百分比只有一份在涨，
涨到 100% 才轮到下一份 —— 看起来还是串行。

### 2. 真因

不是我们的 loop 串行，是**服务端一条用户同一时刻只结算一条学习会话**。
看 v3.4 之前的日志就很清楚：同一个 tick 里给 3 份各发一发，2 发立刻回
`code=500 业务繁忙，请稍后操作`，只有 1 发 200。也就是说服务端那边有一把锁，
并发发多份没有意义，谁抢到槽位谁涨。

### 3. 所以改成"轮转"

原来是"每轮把所有到期的会话都发一遍"：

```
tick 1: A(200) B(繁忙) C(繁忙)
tick 2: A(200) B(冷却中) C(冷却中)      ← B、C 被自己的退避越推越远
...
=> A 一路涨到 100%，B、C 原地不动
```

现在改成"**每轮只发一发，谁最久没被提交过就轮到谁**"：

```
tick 1: A(200, +6s)
tick 2: B(200, +6s)
tick 3: C(200, +6s)
tick 4: A(200, +12s)   ← 距上次已 18s，一次记 18s
...
=> A、B、C 一起往上爬，体感是真并行
```

实现（`autoTick`）：

```objc
NSMutableDictionary *pick = nil;
for (sess in alive) {
if (sess.nextAt > now) continue;
if (!pick || sess.lastTry < pick.lastTry) pick = sess;   // 最久没被提交的
}
if (pick) { pick.lastTry = now; [self autoSubmitSession:pick]; }
```

配套调整：

| 项 | 之前 | 现在 |
| --- | --- | --- |
| 每轮提交数 | 所有到期会话 | **只 1 发** |
| 节拍 | 8s | **6s**（一轮一份，总吞吐不变） |
| 失败退避 | 15/30/45s | **10/20/30s**（别把轮次让出去太久） |
| 满 100% 的会话 | 仍占轮次 | 自动跳过长队 |

### 4. 效果

- 面板里几行会**同时**出现进度条在动，而不是一条动、其余干等；
- 总耗时不变（服务端按真实秒数记账，每份 120 秒），但顺序从"A 全学完 → B 全学完"
变成"A/B/C 轮流各涨一点，一起接近 100%"；
- 哪一份满了，`refreshProgress` 每 2 轮（12 秒）会把所有条的 percent 刷新，
那一行自己变成「已完成」，其余继续轮转。

## 二十三、v3.6 · 自动扫全班 + 视频可拖进度条

### 1. 不用再一份份点开文档了

之前面板里的条目全靠"你点开一次某份文档 / 展开一次某章"才会被抓到
（因为 uni-app 的 JSON 在 JS 里解析，`NSJSONSerialization` 看不到）。
所以第一次必须手动点。

现在改成**主动扫**：

```
Tweak 捕获 App 自己发的 /training/content/list（连同 body、headers）
   └ 引擎 noteTrainingContext 存下来
打开面板（或点「全章续学」）
   └ discoverResourcesWithCompletion:
        1. 重发一次 content/list  → 得到本班所有章节节点
        2. 对每个章节发 training/section-detail {activityId, sectionId}
        3. 每次响应都 learnFromJSONObject → 挖 id / type / resourceTitle / percent
        4. 结束报「扫描完成，共 N 份资源」
   └ 面板 1 秒后自动出现全部条目
```

细节：
- 章节节点判定：`type` 含 `SECTION` 且同时有 `id` 和 `activityId`；
- 上限 30 个章节，逐个串行拉，不并发（避免触发业务繁忙）；
- 面板每次打开都会扫，但引擎有 **30 秒节流**（`_lastDiscoverAt`），不会重复轰接口；
- 没抓到 `content/list` 时会提示"先打开一次培训班的课程列表"。

### 2. 视频：进度条直接拖到 100%

视频行的进度条换成了滑杆（`UISlider`，蓝色填充、灰色轨道，扁平风）：
**按住拖动，松手就把这个进度推给服务端**，完全按百分比，不看时长。

```
拖动 → 松手 → seekVideo:percent:
  ├ POST /learn/attendance/time/open   {mode:LEARN, id, activityId, activityEnrollmentId}
  ├ 拿到 learningToken
  ├ POST /learn/attendance/time/submit {…, learningToken, data:"<总时长 × 百分比/100>"}
  └ 然后 refreshProgress 把真实百分比读回来
```

- `data` 用挖到的视频总时长（`files.duration` / `duration`）乘以你拖到的百分比；
- 挖不到时长时按 7200s 兜底；
- 服务端认不认这个数，看回来的百分比就知道——`←(submit)` 之外，行内的数字是最终答案；
- 文本/PDF 行仍然是自动续学，进度条不可拖（服务端按真实秒数记账，拖也没用）。

### 3. 面板现在的按钮

| 按钮 | 行为 |
| --- | --- |
| 全章续学 | **先扫描全班**，再把所有未完成资源加进队列 |
| 刷新进度 | 重发 `section-detail`，把整章 percent 刷新一遍 |
| 停止 | 停掉所有续学（含轮转） |
| 每行右侧 | 文档：开始学习 / 停止 / 已完成；视频：拖动进度条 + 停止 |

## 二十四、v3.7 · 视频：按 App 的真实形状发 + 日志抓流量

### 1. 视频为什么之前不动

两个可疑点，一起改了：

| 点 | 之前 | 现在 |
| --- | --- | --- |
| `data` 类型 | 发字符串 `"3600"` | 先发**数字**（`training/index.vue` 里 `data: this.mediaInfo.content` 就是数字），失败再退回 `submits-resource` + 字符串 |
| 接口 | 只打 `learn/attendance/time/submit` | `time/submit` 不认就自动退回 `activity-resource/submits-resource`（课程页用的是这个） |
| 开关接口 | 只打 `time/open` | `time/open` 打不通就退回 `open-resource` 拿 session |

现在的视频推送流程：

```
seekVideo:percent:
  ├ time/open {mode,LEARN,id,activityId,activityEnrollmentId}
  │    └ 失败 → open-resource（同一份资源，另一条接口）
  ├ 拿 learningToken
  ├ time/submit {…, learningToken, data: <数字秒>}
  │    └ 失败 → submits-resource {…, data: <字符串秒>}
  └ refreshProgress 读回真实百分比
```

### 2. 进度条换成自绘轨道

`UISlider` 在 table cell 里会被列表的纵向 pan 抢手势，拖不到头。改成一个自绘的
`CTSTrack`（灰轨道 + 蓝填充 + 白色圆点）：

```objc
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:self];
    return fabs(v.x) > fabs(v.y);    // 横向才接管，竖滑留给列表
}
```

按住往右拖到最右，松手 → `onCommit(100)` → 走上面的视频推送流程。
横向手势归轨道、纵向归列表，互不干扰。

### 3. 面板新增「日志」（抓视频流量用）

面板右上角现在是 `日志 | 关闭`。点「日志」进去：

- 全屏等宽字体日志，**自动滚到最新**；
- 顶部开关「只看学习接口」：默认只筛 `/open-resource`、`/submits-resource`、
  `/time/open`、`/time/submit`、`/section-detail`、`/content/list` 以及引擎的
  「视频…」「视频上报…」「扫描…」几类行；
- 底部三个按钮：`复制全部` / `清空` / `关闭`；
- 缓冲 800 行，环形覆盖，只存内存不落盘。

另外把 `time/open`、`open-resource` 的**返回体**也纳入了记录（之前只记
`submits-resource` / `time/submit`），所以视频这一段现在是"请求 + 返回"都能看到。

### 4. 你现在该做的

1. 进培训班 → 点开任意一个视频 → 让它播 10 秒左右；
2. 双指双击唤球 → 点球 → 右上「日志」→ 打开「只看学习接口」；
3. 把里面和视频有关的那几段复制发我（尤其 `time/open` 的请求体和返回体、
   以及播放过程中 App 自己发的那条 `time/submit` 的 `data` 到底是什么）。

有了这几行，视频的 `data` 口径、接口路径、以及服务端是按"秒数"还是按"百分比"记账，
一眼就能定死；我现在这一版是按 `training/index.vue` 的写法猜的，日志一到就能改成确定的。

## 二十五、v3.8 · 视频真正的形状找到了

### 1. 真机日志里的决定性一行

22:07:55，**App 自己**发的那一条视频上报：

```json
POST /gateway/activity/api/learn/attendance/time/submit
{"mode":"LEARN","activityId":"1541448723447083009",
 "activityEnrollmentId":"1580306513735831552","data":"125.0"}
```

对比我们之前发的：

```json
{"mode":"LEARN","id":"1541448807962877952","activityId":"…",
 "activityEnrollmentId":"…","learningToken":"eyJ…","data":7200}
```

差别就三个字：**多给了 `id` 和 `learningToken`**，而 App 一个都不给。
结果就是我们的请求返回 `code=200 请求成功`，但进度一动不动（`本节进度 1/4` 从头到尾没变）。

也就是说：视频上报**不需要**资源 id、也不需要 token，服务端只认
`{mode, activityId, activityEnrollmentId, data}` 这个形状，
`data` 是**字符串形式的秒数**（`"125.0"` 是 App 记录的播放位置）。

### 2. 两条改动

**(a) 改 App 自己那次上报的 data（主力路线）**

`CTSFixSubmitRequest` 里，凡是 `/time/submit`：

```objc
double dur = [[CTSSkipEngine shared] durationForCurrentVideoOrDefault:7200];
d[@"data"] = [NSString stringWithFormat:@"%.1f", dur];   // 整段时长
```

请求的 id、token、时机全部不动，只把"看到第几秒"改成"整段时长"。
这条走的是 App 自己的会话，服务端没有理由不认。

`/submits-resource` 那条也一并处理：data < 120 时同样抬到整段时长。

**(b) 滑杆触发"形状探测"**

拖动视频进度条松手后，不再只发一种形状，而是依次试四种，每试一发就回读 percent：

| 形状 | body |
| --- | --- |
| A | 无 id / 无 token，`data` 字符串秒（**App 的真实形状**） |
| B | 带 id + token，`data` 字符串秒 |
| C | 带 id + token，`data` 数字秒 |
| D | 先 `activity-resource-punch/list`，再发 A |

日志会依次打印：

```
视频100% 试形状 A 无id无token/字符串秒（data=7200.0s）
视频形状返回：HTTP 200 200
形状后回读：33.2%
视频100% 试形状 B 带id+token/字符串秒 …
```

哪一种形状之后 `形状后回读` 的数字变了，就是它。到那时把其余三种删掉，视频就定型了。

### 3. 这次要看的东西

拖一次视频进度条到 100%，然后把日志里这几行发我：

- `✎ 视频上报 data … -> …（整段时长）`（说明改写命中）
- `试形状 X` → `视频形状返回` → `形状后回读`

如果是 A 之后回读涨了：视频彻底解决，我把 B/C/D 删掉。
如果四种都不涨：说明视频的百分比不是这条接口算的（可能要 `punch` 记录或播放器事件），
那我就去查 `activity-resource-punch` 的提交接口。

## 二十六、v3.9 · 视频类型自动识别 + 日志内嵌

### 1. 为什么行变成了 RES

面板里的类型来自 `learnFromJSONObject` 挖的 `type`。`training/section-detail` 返回的条目
里，视频那几条的 `type` 没被挖到（键名不是 `type`/`resourceType`，或在子对象里），
于是候选被记成 `RES`，行里就没有滑杆——只有你**点开过**的那一条，因为走了
`time/open`，才被认成 VIDEO。

### 2. 三条识别通道（任一条命中就变 VIDEO）

| 通道 | 依据 | 何时生效 |
| --- | --- | --- |
| A. `time/open` | 只有视频会打这个接口，**铁证** | 点开视频的瞬间 |
| B. 文件后缀 + 时长 | `files.url` 以 `.mp4/.m3u8/.flv/.mov` 结尾且 `files.duration > 0` | 扫描时（不用点开） |
| C. 多键挖掘 | `type / resourceType / pandoraType / activityResourceType / resourceTypeName`，再退到 `resource.type` | 扫描时 |

另外加了 `markResource:asType:`：

- 打 `time/open` → 强制标 `VIDEO`；
- 打 `open-resource` → 标 `DOC`，但**不会覆盖**已知的 VIDEO（视频优先）。

```objc
- (void)markResource:(NSString *)rid asType:(NSString *)type;
```

所以：**已经标成 VIDEO 的，不会再被扫描刷回 RES。**

### 3. 视频推送收敛成唯一有效形状

v3.8 的四种形状探测证明了哪一条有效（日志里 `形状 C` 之后 `回读 100.0%`）：

```
time/open  →  time/submit {mode, id, activityId, activityEnrollmentId,
                           learningToken, data: <数字秒>}
```

- A（无 id 无 token）→ `业务繁忙`；
- B（字符串秒）→ `业务繁忙`；
- **C（数字秒）→ 200 且 percent 直接 100%**。

现在只发 C，撞 `业务繁忙` 就 2.5 秒后重试一次，不再四种乱轰（之前那波请求风暴
也是"业务繁忙"的主要来源）。

### 4. 日志改成内嵌

原来「日志」会 `presentViewController` 一个全屏页，比面板大一圈，很难看。
现在直接嵌在面板里：点「日志」→ 列表区域变成日志文本，按钮变「列表」，点回切回进度列表。

```objc
- (void)doLog {
    self.showingLog = !self.showingLog;
    self.logView.hidden = !self.showingLog;
    self.table.hidden = self.showingLog;
    [self.logButton setTitle:self.showingLog ? @"列表" : @"日志" ...];
    if (self.showingLog) [self refreshLog];   // CTSLogText(YES)：只看学习接口
}
```

日志区 `frame == 表格的 frame`，所以尺寸永远和面板一致；每秒随 `reload` 一起刷新，
自动滚到最新。

## 二十七、v4.0 · 首扫就认出视频 + 一键清空已完成

### 1. RES 的真正原因（不是挖不到，是挖到太晚没同步）

候选条目是在**第一次见到这个 id** 时创建的：

```objc
c[@"type"] = up.length ? up : @"RES";     // ← 这一刻没有 type，就永久写成 RES
```

而 `type` 往往出现在**另一个**（外层）字典里，那一份来得比创建候选晚。
于是 `_types` 更新了，候选里的 `type` 还停在 `RES`，面板读的是候选的 `type` —— 就一直是 RES。
你点开一次视频走 `time/open` 虽然把它标成 VIDEO，但只标了 `_types`，候选还是 RES；
下次扫描重新建候选，又会退回 RES。

三处一起改：

| 位置 | 改法 |
| --- | --- |
| `learnFromJSONObject` | 挖到 `type` 时，**同步更新候选里的同一条** |
| `progressSnapshot` | 优先读 `_types[rid]`，没有再退回候选里的 |
| 快照推断 | 类型不明但 `duration > 0` → 判定为 `VIDEO`（PDF/课件没有 duration） |

所以现在是"扫一遍就全对"：文档显示 PDF/DOC，视频显示 VIDEO 并带滑杆，不用再一个个点开。

### 2. 全章续学把视频也包进来

原来的批量只处理文档（视频被 `continue` 跳过）。现在：

```objc
if (VIDEO || AUDIO) {
    // 直接按 100% 推，错开 1.5 秒，避免撞"业务繁忙"
    dispatch_after(i * 1.5s, ^{ [self pushVideo:rid percent:100]; });
    continue;
}
```

文档继续走轮转续学（每 6 秒一份），视频走 `time/open → time/submit(数字秒)`，
两条线各用各的接口，互不挤占。

### 3. 新按钮：清空已完成

底部栏现在是四个：`全章续学 | 刷新进度 | 清空已完成 | 停止`

`clearCompleted` 做的事：

- 从候选里移除所有 `percent >= 100` 的条目（面板立刻只剩没学完的）；
- 同时清掉这些条目的会话，避免它们占轮次；
- **只动本地显示与队列，不碰服务端任何数据** —— 清了之后刷新进度还会回来。

### 4. 面板尺寸

日志改成内嵌（上一版已做），面板 / 日志 / 列表三者共用同一块矩形（`logView.frame = table.frame`），
不会出现"日志页比面板大一圈"的情况。

## 二十八、v4.1 · PDF 为什么后来要"点进去"才行

### 1. 我确实改过 PDF 相关的东西（逐版列出来）

| 版本 | 对 PDF 的改动 | 影响 |
| --- | --- | --- |
| v3.6 | 只排除视频，其余全按文档处理 | **文档不需要点开**，扫描后直接排队续学 |
| v3.7 | `submits-resource` 的 `data < 120` 时抬到"整段时长" | 文档的提交**没有 data**，实际不受影响 |
| v3.8 | 同上，另外加了视频形状探测 | 同上 |
| v3.9 | `open-resource` → `markResource:@"DOC"`；类型同步 | 只影响显示，不影响提交 |
| **v4.0** | **把视频并入"全章续学"**，每隔 1.5 秒就发一发 `time/open + time/submit` | **这就是退化点**（见下） |

### 2. 退化点：视频在抢那条唯一的"结算槽"

服务端一条用户同一时刻只结算一条学习会话（前几版日志反复验证过）。
v4.0 把视频塞进批量后是这么发的：

```
t=0.5s  视频A: time/open + time/submit   ← 占住槽位
t=2.0s  视频B: time/open + time/submit   ← 又占
t=3.5s  视频C: ...
与此同时：文档 X 的 submits-resource → 业务繁忙
```

于是文档的提交被打回、退避（10s→30s），越退越靠后，表现就是
**"文档不动了，除非你点进去"** —— 点进去时 App 自己建了会话，才把那一份推动。

而 v3.6 只有文档在队列里，每 6 秒一发，从来没人抢，所以"直接获取就能学"。

### 3. v4.1：所有资源共用一条队列

```
autoCompleteSection → 每个资源都建一个会话，打上 kind: doc / video
autoTick（每 6 秒）：
挑"最久没被提交过"的那一份
├ kind = doc   → submits-resource（每 3 轮无 token 就先 open，下一轮再提交）
└ kind = video → time/open + time/submit（数字秒，一次推满 100%）
```

要点：

- **每轮只发一发**，视频不再 1.5 秒连发，不会占住槽位饿死文档；
- 文档会话首次提交前只做 `open`，下一轮再 `submit`，避免同一轮内两发撞车；
- 如果 App 刚打开过这一份，直接**借它的 token**，连 open 都省了；
- 视频推满后，下一轮 `refreshProgress` 读到 100% 就自动标 `已完成`、退出队列。

### 4. 结论

- 文档：和 v3.6 一样，**扫描后自己就能学，不需要点进去**；
- 视频：仍然是一次推满（`data` 数字秒，已实证 200 + 100%）；
- 两者现在**共用同一条 6 秒队列**，服务端那条"一次只结算一个"的规则从敌人变成了队友。

## 二十九、v4.2 · 点一次「全章续学」，面板上全部自动开跑

### 1. 之前为什么"点了没反应"

`discoverResourcesWithCompletion:` 有 30 秒节流，而且节流时是**直接 return**：

```objc
if (_discovering) return;
if (now - _lastDiscoverAt < 30) return;      // ← done 永远不回调
```

而「全章续学」的排队动作写在 `done` 回调里：

```objc
[e discoverResourcesWithCompletion:^(NSInteger found) {
    [e autoCompleteSection];      // ← 节流时这一行永远不执行
    ...
}];
```

所以打开面板时已经自动扫过一次（30 秒内），你再点「全章续学」正好踩进节流窗口 ——
回调不触发 → 不排队 → 面板上谁也没开始。这不是队列的问题，是**回调丢了**。

### 2. 修法

**(a) 扫描回调不再丢**

```objc
@synchronized (self) {
    busy = _discovering;
    throttled = (now - _lastDiscoverAt < 30);
    if (!busy) { _discovering = YES; _lastDiscoverAt = now; ... }
    if (done) [_discoverCompletions addObject:[done copy]];   // 先登记
}
if (busy) return;                   // 正在扫 → 扫完统一回调
if (throttled) {                    // 刚扫过 → 立刻回报当前数量
    [self finishDiscover:[self resourceCount]];
    return;
}
```

`finishDiscover:` 会把登记的回调**全部**调一遍，所以不管扫描是刚跑过、正在跑、
还是跑出错了，调用方都能拿到回调。

**(b) 「全章续学」分两步，谁也不等谁**

```objc
- (void)doAll {
    [e autoCompleteSection];      // 1. 手上已有的先全部排队（瞬间生效）
    [e refreshProgress];
    [e discoverResourcesWithCompletion:^(NSInteger found) {
        [e autoCompleteSection];  // 2. 扫完把新挖到的再补一次
        [e refreshProgress];
    }];
}
```

所以点下去立刻能看到「批量开始：N 个资源」，扫描完成后如果又发现新的，
会自动再补一次，**不需要你逐个点行里的「开始学习」**。

**(c) 运行上限从"40 轮"改成"45 分钟"**

以前 40 轮 × 6 秒 ≈ 4 分钟就停，条目一多（10 份 PDF 就 20 分钟）必然半途而废。
现在按时间兜底：`elapsed > 45 * 60` 才停，面板上多少份都能排完。

### 3. 现在的完整动作

```
点「全章续学」
  ├ 立刻：面板里所有未完成资源 → 进队列（状态变「学习中」）
  ├ 同时：扫描全班章节（30 秒节流，不会重复轰接口）
  ├ 扫完：把新挖到的资源再补进队列
  └ 之后每 6 秒轮一份：文档 submits-resource，视频 time/open+submit(数字秒)
       满了就变「已完成」；点「清空已完成」可以把它们从面板移除
```

## 三十、v4.3 · 去掉日志 + 文档双会话叠加计时

### 1. 日志全删

- 面板头部的「日志」按钮、`logView`、`showingLog`、`refreshLog`、`gCTSLogBuf`、`CTSLogText` 全部移除；
- 只保留 `NSLog`，需要抓流量时用 `idevicesyslog | grep CourseSkip`；
- 面板头部只剩「关闭」，底部四个按钮不变。

### 2. 文档 120 秒：能做的和不能做的

先说实话：**这 120 秒是服务端按真实时间算的**。

| 尝试过 | 结果 |
| --- | --- |
| 改 `learningToken` 里的 START/LAST（回拨 7200s） | 一律 `code=500 业务繁忙` —— 服务端验签 |
| 给文档 submit 塞 `data=7200` | 200，但百分比只涨 5%（`data` 被忽略） |
| `open-resource` 返回的 `content` | 是上次阅读位置，不参与百分比 |

所以"一次提交直接 100%"这条路，协议上是堵死的。

但有两个**真的能省时间**的点，这一版都做了：

**(a) 每次提交后换用新的 token**

服务端在 `submits-resource` 的返回里会给一条**新的 `learningToken`**（里面的
`TOKEN_LAST_TRACK_TIME_KEY` 已经更新）。我们以前一直拿旧 token 反复提交，
很多次直接被判"业务繁忙"——那些秒数就白等了。

现在每次成功后立刻把该会话的 token 换成新的（`slot[@"tk"] = fresh`），
失效的会话会被丢掉并重开。**结果：同样的 120 秒，浪费的少了。**

**(b) 每份文档挂两条会话，叠加计时**

```
t=0s   open #1 → token A
t=0s   submit A      → 记 ~0s（刚开）
t=6s   submit A      → 记 ~6s
t=20s  open #2 → token B       ← 第二条会话
t=26s  submit A/B 轮流…
```

两条会话各自有一段"距上次记账"的时钟。如果服务端是**按 enrollment 累加**的
（最可能），两份时钟相加 ≈ 2 倍速度，120 秒的文档约 60 秒到 100%。

如果服务端按 (user, resource) 只留一条会话，那条数不变、但也不会更差，
面板上照样能看到百分比在涨。

### 3. 面板现在的样子

```
已完成 3/4 · 续学中 1
1. xxx.pdf                    100.0%
[PDF] ━━━━━━━━━━━━━━━  [已完成]
2. 2.1.2工器具使用-断丝取出器   67.9%
[VIDEO] ━━━━━━━━━  ○──  [停止]
3. xxx.pdf                     42.5%
[PDF] ━━━━━━━───────  [停止]
[全章续学] [刷新进度] [清空已完成] [停止]
```

日志按钮没了，面板尺寸不变；`清空已完成` 仍然能把满 100% 的条目从面板移走。

## 三十一、v5.0 · 毛玻璃 + 弹簧动效 + 清空菜单

### 1. 清空功能扩展

底部第三个按钮从「清空已完成」改成「清空」，点开是系统 Action Sheet：

| 选项 | 行为 |
| --- | --- |
| 只清空已完成 | `clearCompleted`：把 `percent ≥ 100` 的条目从候选和队列里移掉 |
| 清空全部（红色） | `stopAuto` + `clearAll`：条目、会话、percent 缓存、标题全清，任务停掉 |
| 取消 | — |

```objc
- (void)clearAll {
@synchronized (self) {
[_autoSessions removeAllObjects];
[_candidates removeAllObjects];
[_percents removeAllObjects];
[_titles removeAllObjects];
_autoRunning = NO; _discovering = NO; _docRunning = NO;
}
[self report:@"已清空全部条目"];
}
```

两者都**只动本地显示与队列，不碰服务端学时**。

### 2. 弹簧动画（UIKit spring）

统一用一个封装，damping 越小越弹：

```objc
static void CTSSpring(NSTimeInterval duration, CGFloat damping, CGFloat velocity,
void (^anim)(void), void (^done)(BOOL)) {
[UIView animateWithDuration:duration delay:0
usingSpringWithDamping:damping initialSpringVelocity:velocity
options:(UIViewAnimationOptionAllowUserInteraction |
UIViewAnimationOptionBeginFromCurrentState)
animations:anim completion:done];
}
```

| 动作 | 参数 | 观感 |
| --- | --- | --- |
| 小球登场 | `0.68s, damping 0.58, velocity 1.1`，从 `scale 0.5 / alpha 0` 弹到原样 | 有回弹、不拖沓 |
| 点小球 | 先 `0.18s` 缩到 `0.86`，再 `0.5s damping 0.55` 弹回 | 按下有"咯"一下的手感 |
| 面板弹出 | `0.62s, damping 0.74, velocity 0.9`，`scale 0.86 → 1`，阴影同步淡入 | 像系统面板 |
| 面板收起 | `0.26s, damping 1.0`，缩到 `0.9` + 淡出 | 干脆、不粘手 |
| 小球重新出现 | `0.6s, damping 0.62` | 与首次登场一致 |

### 3. 毛玻璃卡片

```
sheet(UIView, 无裁剪, 只负责阴影)
└ glass(UIVisualEffectView, SystemMaterial, 24 圆角, 连续曲率, 白色 18% 描边)
└ contentView(标题 / 摘要 / 表格 / 四个胶囊按钮)
```

- 阴影：`opacity 0.22 / radius 26 / offset (0,12)`，弹出时从 0 淡到 0.22；
- 圆角用 `kCACornerCurveContinuous`（苹果的连续曲率，比普通圆角更"软"）；
- 表格与单元格背景全透明，毛玻璃透出来；分隔线改成 `white 12%`；
- 类型 chip 改成 `white 14%` 半透明，进度条轨道 `systemGray5`；
- 底部四个按钮改成玻璃胶囊：`white 12%` 填充 + `0.5pt` 白 16% 描边 + 连续圆角；
- 小球本体：`SystemUltraThinMaterial` 毛玻璃 + 绿色 28% 氛围光 + 白色 45% 高光边 + 绿色投影（`shadowOpacity 0.35, radius 10`）。

### 4. 布局没变

卡片仍是 `min(屏宽-28, 420) × min(屏高-150, 560)`，仍可长按顶部拖动，
卡片外的触摸照旧穿透给下层 App（`CTSPassWindow.hitTest` 返回 nil）。

## 三十二、v5.0.1 · 清空菜单为什么点不到

### 1. 现象

点「清空」弹出来的 Action Sheet 整个贴在面板下方，**点不动**，触摸全被下层的 App 吃掉了。

### 2. 原因

面板窗口是 `CTSPassWindow`，它的 `hitTest` 只认卡片矩形：

```objc
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!CGRectContainsPoint(self.cardView.bounds, p)) return nil;   // 卡片外 → 放行给下层
    return hit;
}
```

而 `UIAlertController` 是以 **presentedViewController** 的形式挂在面板 VC 上的，
它渲染在卡片**下方**（屏幕底部），属于"卡片外"——于是每一个点击都被 `hitTest` 判成 nil，
穿透给了下面的 App。这跟"清空菜单"本身没关系，任何从面板弹出来的系统弹窗都会这样。

### 3. 修法：菜单做进面板里

不再用 `UIAlertController`，改成面板内部的一层覆盖视图（`doClearMenu`）：

```
glass.contentView
 ├ 表格 / 底部四个按钮
 └ overlay(黑色 26% 遮罩，铺满卡片)
     └ menu(UIVisualEffectView · SystemMaterial · 16 圆角 · 白 18% 描边)
         ├ 标题「清空面板」+ 副标题「只影响这里的显示与队列，不改服务端学时」
         ├ 只清空已完成   → clearCompleted
         ├ 清空全部（红） → stopAuto + clearAll
         └ 点遮罩任意空白 → 收起
```

细节：

- 遮罩和菜单都在卡片矩形内，`hitTest` 自然放行，**点得到**；
- 遮罩的 `UITapGestureRecognizer` 实现 `shouldReceiveTouch:`，点到菜单卡片内的触摸不算"点外面"，
  所以按按钮不会顺手把菜单关掉再触发一次；
- 出现/收起都是弹簧：`0.5s damping 0.78`（从下方 26pt 弹起 + 遮罩淡入）、
  `0.24s damping 1.0`（下沉 18pt 淡出后移除）；
- 面板 `doClose` 或尺寸变化（转屏）时，菜单自动收起，不会留下孤儿遮罩。

### 4. 现在的交互

点「清空」→ 面板底部升起一个小玻璃菜单 → 选一项 → 菜单收起、列表立刻刷新。
整个过程都在卡片内部完成，不会再有"点不动"的情况。
