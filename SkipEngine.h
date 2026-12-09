//
//  SkipEngine.h
//  CourseSkip v1.1（带自检）
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface CTSSkipEngine : NSObject

+ (instancetype)shared;

/// 诊断回调：每组上报的结果都会回一行文本，Tweak 层负责弹窗/打日志
@property (nonatomic, copy, nullable) void (^diagnosticBlock)(NSString *line);

/// 从任意 JSON 里抠 resourceId -> duration(秒)，并记录 activityId / activityEnrollmentId
- (void)learnFromJSONObject:(id)obj;

- (nullable NSNumber *)durationForResource:(nullable NSString *)resourceId;

- (void)noteBaseURL:(nullable NSURL *)url;

/// 记录 App 自己发出的提交请求体，作为复刻模板
- (void)noteSubmitTemplate:(NSDictionary *)body forPath:(NSString *)path;

/// 记录最近一次章节详情请求，用于回查百分比
- (void)noteSectionRequest:(NSString *)path
                      body:(NSDictionary *)body
                   baseURL:(NSURL *)baseURL
                   headers:(NSDictionary<NSString *, NSString *> *)headers;

/// 只缓存会话，不上报（避免和按钮重复）
- (void)cacheSessionOnly:(NSString *)resourceId
              activityId:(NSString *)activityId
    activityEnrollmentId:(NSString *)enrollmentId
           learningToken:(NSString *)learningToken
                 extras:(NSDictionary *)extras;

/// 一键满分：自己 open 一次拿新会话，紧接着单发一次上报
- (void)forceComplete;

/// 记住这次 open 的请求，用于上报后回读验证
- (void)rememberOpen:(NSString *)path
                body:(NSDictionary *)body
             baseURL:(NSURL *)baseURL
             headers:(NSDictionary<NSString *, NSString *> *)headers;

/// 打开资源后：立刻用同一 token 试报满分，并把服务端返回原样回传
- (void)completeResourceWithId:(NSString *)resourceId
                    activityId:(NSString *)activityId
          activityEnrollmentId:(NSString *)enrollmentId
                 learningToken:(NSString *)learningToken
                      resource:(nullable NSDictionary *)resource
                        extras:(nullable NSDictionary *)extras
                    submitPath:(NSString *)submitPath
                       baseURL:(NSURL *)baseURL
                       headers:(nullable NSDictionary<NSString *, NSString *> *)headers;

/// 章节展开：整章资源排队刷
- (void)completeSectionResources:(NSArray *)resources
                      activityId:(nullable NSString *)activityId
                         baseURL:(NSURL *)baseURL
                         headers:(nullable NSDictionary<NSString *, NSString *> *)headers;

#pragma mark - 文档类（PDF / OFFICE / ARTICLE / H5 / SCORM）

/// 自动续学：当前这份文档。服务端只认「距上次记账的真实秒数」，
/// 所以这里每 6 秒替它记一笔，直到 percent=100（约 2 分钟，可离开页面）
- (void)autoCompleteDocument;

/// 自动续学：章节里所有未满的资源，并行跑（每个资源一条会话，互不干扰）
- (void)autoCompleteSection;

/// 停掉自动续学
- (void)stopAuto;

/// 是否在跑
@property (nonatomic, assign, readonly) BOOL autoRunning;

/// 正在续学的资源份数（悬浮球用它显示 100%·N）
@property (nonatomic, assign, readonly) NSInteger activeSessionCount;

/// 手上是否有"刚打开过的文档"（决定 100% 球是单份还是全章）
@property (nonatomic, assign, readonly) BOOL hasCurrentDocument;

/// 引擎最近一句话（悬浮球下面那行状态就显示它）
@property (nonatomic, copy, readonly, nullable) NSString *lastMessage;

/// 当前这份文档是否已经在续学队列里
- (BOOL)isCurrentDocumentActive;

/// 指定资源加入续学（面板里每行的「开始学习」）
- (void)autoCompleteResource:(NSString *)resourceId;

/// 停掉指定资源的续学（面板里同一行再点一次）
- (void)stopResource:(NSString *)resourceId;

/// 记住培训班上下文（App 自己发的 content/list 请求），扫描全靠它
- (void)noteTrainingContext:(NSString *)path body:(NSDictionary *)body
                    headers:(NSDictionary<NSString *, NSString *> *)headers;

/// 自动扫描本培训班下所有章节的资源（不用再一份份点进去）
- (void)discoverResourcesWithCompletion:(nullable void (^)(NSInteger found))done;

/// 视频：直接把进度推到 pct（滑杆用）。会依次试几种上报形状，看哪种被服务端认
- (void)seekVideo:(NSString *)resourceId percent:(double)pct;

/// 强标记某个资源的类型（App 打 time/open 就是铁证是视频）
- (void)markResource:(nullable NSString *)resourceId asType:(nullable NSString *)type;

/// 当前打开的视频资源 id 与它被挖到的总时长（给 Tweak 改写 App 自己那次上报用）
- (nullable NSString *)currentVideoResourceId;
- (double)durationForCurrentVideoOrDefault:(double)fallback;

/// 面板用的快照：@[{id,title,type,percent,running,full}]
- (NSArray<NSDictionary *> *)progressSnapshot;

/// 重新拉一次本节进度，回报「已完成 X/Y」
- (void)refreshProgress;

/// 清空已完成：把满 100% 的从面板里移掉（不改服务端数据，只是不再显示/续学）
- (void)clearCompleted;

/// 清空全部：面板里所有条目都移除，同时停掉在跑的任务
- (void)clearAll;

/// 从响应里挖到的资源类型与百分比
- (nullable NSString *)typeForResource:(nullable NSString *)resourceId;
- (double)percentForResource:(nullable NSString *)resourceId;

+ (NSString *)javaScriptPayload;

@property (nonatomic, assign, readonly) NSUInteger completedCount;

@end

NS_ASSUME_NONNULL_END
