//
//  Tweak.x
//  CourseSkip v5.0.1 —— 清空菜单改为面板内嵌（原 UIAlertController 落在卡片外，点不到）
//

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "SkipEngine.h"

static NSString *const kCTSBypass = @"X-CTS-Bypass";
static NSUInteger gCTSHits = 0;

static void CTSLogLine(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSLog(@"[CourseSkip] %@", line);
}

#pragma mark - 主题

static UIColor *CTSInk(void)   { return [UIColor labelColor]; }
static UIColor *CTSSub(void)   { return [UIColor secondaryLabelColor]; }
static UIColor *CTSGreen(void) { return [UIColor colorWithRed:0.13 green:0.72 blue:0.42 alpha:1]; }
static UIColor *CTSBlue(void)  { return [UIColor colorWithRed:0.20 green:0.52 blue:0.96 alpha:1]; }

#pragma mark - 动效 & 玻璃

// 苹果味的弹簧：damping 越小越弹，velocity 是初速度
static void CTSSpring(NSTimeInterval duration, CGFloat damping, CGFloat velocity,
                      void (^anim)(void), void (^done)(BOOL finished)) {
    [UIView animateWithDuration:duration delay:0
         usingSpringWithDamping:damping initialSpringVelocity:velocity
                        options:(UIViewAnimationOptionAllowUserInteraction |
                                 UIViewAnimationOptionBeginFromCurrentState)
                     animations:anim completion:done];
}

static UIVisualEffectView *CTSGlass(UIView *container) {
    UIVisualEffectView *v =
        [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.layer.cornerRadius = 24;
    v.layer.cornerCurve = kCACornerCurveContinuous;
    v.clipsToBounds = YES;
    v.layer.borderWidth = 0.5;
    v.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    [container addSubview:v];
    return v;
}

#pragma mark - 小组件

static UIButton *CTSPillButton(NSString *title, UIColor *tint, id target, SEL sel) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    // 毛玻璃上的半透明胶囊：白 12% 填充 + 极细描边
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 12;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    b.layer.borderWidth = 0.5;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    b.tintColor = tint;
    [b addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

#pragma mark - 穿透窗口（卡片外的触摸直接交给下层 App）

@interface CTSPassWindow : UIWindow
@property (nonatomic, weak) UIView *cardView;
@end

@implementation CTSPassWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit) return nil;
    UIView *card = self.cardView;
    if (!card) return nil;                       // 没有卡片就别挡路
    CGPoint p = [card convertPoint:point fromView:self];
    if (!CGRectContainsPoint(card.bounds, p)) return nil;   // 点到卡片外 → 放行给下层
    return hit;
}
@end

@class CTSHost;
@class CTSPanel;

static CTSHost *gCTSHost;
static UIWindow *gCTSPanelWin;      // 面板窗口（穿透）
static UIWindow *gCTSBallWin;       // 小球窗口（穿透）
static CGPoint gCTSBallGrab;        // 拖小球时手指在球内的落点
static CTSPanel *gCTSPanel;
static const void *kCTSGestureKey = &kCTSGestureKey;

#pragma mark - 可拖进度轨道（视频行用）

@interface CTSTrack : UIView
@property (nonatomic, assign) double value;      // 0~100
@property (nonatomic, copy) void (^onCommit)(double pct);
- (void)setPercent:(double)pct;
@end

@implementation CTSTrack {
    UIView *_track;
    UIView *_fill;
    UIView *_dot;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _track = [UIView new];
        _track.backgroundColor = [UIColor systemGray5Color];
        _track.layer.cornerRadius = 2;
        _track.userInteractionEnabled = NO;
        [self addSubview:_track];

        _fill = [UIView new];
        _fill.backgroundColor = CTSBlue();
        _fill.layer.cornerRadius = 2;
        _fill.userInteractionEnabled = NO;
        [self addSubview:_fill];

        _dot = [UIView new];
        _dot.backgroundColor = [UIColor whiteColor];
        _dot.layer.cornerRadius = 7;
        _dot.layer.borderWidth = 2;
        _dot.layer.borderColor = CTSBlue().CGColor;
        _dot.userInteractionEnabled = NO;
        [self addSubview:_dot];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
        [self addGestureRecognizer:pan];
        self.backgroundColor = [UIColor clearColor];
    }
    return self;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (![g isKindOfClass:UIPanGestureRecognizer.class]) return NO;
    CGPoint v = [(UIPanGestureRecognizer *)g velocityInView:self];
    return fabs(v.x) > fabs(v.y);      // 横向才接管，竖滑留给列表滚动
}

- (void)onPan:(UIPanGestureRecognizer *)g {
    CGPoint p = [g locationInView:self];
    CGFloat w = self.bounds.size.width - 14;
    double v = w > 1 ? ((p.x - 7) / w) * 100.0 : 0;
    v = MAX(0, MIN(100, v));
    [self setPercent:v];

    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        if (self.onCommit) self.onCommit(self.value);
    }
}

- (void)setPercent:(double)pct {
    self.value = pct;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    _track.frame = CGRectMake(7, h / 2 - 2, w - 14, 4);
    CGFloat fw = _track.bounds.size.width * MAX(0.0, MIN(1.0, self.value / 100.0));
    _fill.frame = CGRectMake(7, h / 2 - 2, fw, 4);
    _dot.frame = CGRectMake(7 + fw - 7, h / 2 - 7, 14, 14);
}

@end

#pragma mark - 行（纯 frame 布局，规避 Auto Layout 坑）

@interface CTSRowCell : UITableViewCell
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UILabel *chip;
@property (nonatomic, strong) UILabel *pctLab;
@property (nonatomic, strong) UIView *track;
@property (nonatomic, strong) UIView *fill;
@property (nonatomic, assign) double pct;
@property (nonatomic, strong) UIButton *actBtn;
@property (nonatomic, strong) CTSTrack *seek;
@property (nonatomic, copy) NSString *rid;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, copy) void (^onToggle)(NSString *rid, BOOL running);
@property (nonatomic, copy) void (^onSeek)(NSString *rid, double pct);
- (void)applyRow:(NSDictionary *)row index:(NSInteger)index;
- (void)tapped;
@end

@implementation CTSRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        UIView *sel = [UIView new];
        sel.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        self.selectedBackgroundView = sel;

        _name = [UILabel new];
        _name.font = [UIFont systemFontOfSize:14];
        _name.lineBreakMode = NSLineBreakByTruncatingTail;
        [self.contentView addSubview:_name];

        _pctLab = [UILabel new];
        _pctLab.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium];
        _pctLab.textAlignment = NSTextAlignmentRight;
        [self.contentView addSubview:_pctLab];

        _chip = [UILabel new];
        _chip.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
        _chip.textColor = CTSSub();
        _chip.textAlignment = NSTextAlignmentCenter;
        _chip.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _chip.layer.cornerRadius = 4;
        _chip.clipsToBounds = YES;
        [self.contentView addSubview:_chip];

        _track = [UIView new];
        _track.backgroundColor = [UIColor systemGray5Color];
        _track.layer.cornerRadius = 2;
        [self.contentView addSubview:_track];

        _fill = [UIView new];
        _fill.layer.cornerRadius = 2;
        [_track addSubview:_fill];

        _seek = [[CTSTrack alloc] initWithFrame:CGRectZero];
        _seek.hidden = YES;
        __weak typeof(self) ws = self;
        _seek.onCommit = ^(double pct) {
            if (ws.onSeek) ws.onSeek(ws.rid, pct);
        };
        [self.contentView addSubview:_seek];

        _actBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        _actBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        _actBtn.layer.cornerRadius = 13;
        _actBtn.clipsToBounds = YES;
        [_actBtn addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:_actBtn];
    }
    return self;
}

- (void)applyRow:(NSDictionary *)row index:(NSInteger)index {
    BOOL full = [row[@"full"] boolValue];
    BOOL running = [row[@"running"] boolValue];
    double pct = [row[@"percent"] doubleValue];
    if (pct < 0) pct = 0;
    self.pct = pct;

    self.rid = [row[@"id"] description];
    self.running = running;
    self.name.text = [NSString stringWithFormat:@"%ld. %@", (long)(index + 1), row[@"title"]];
    self.name.textColor = CTSInk();
    self.chip.text = [row[@"type"] description].length ? [row[@"type"] description] : @"RES";
    self.pctLab.text = pct > 0 ? [NSString stringWithFormat:@"%.1f%%", pct] : @"0%";
    self.pctLab.textColor = full ? CTSGreen() : (running ? CTSBlue() : CTSSub());
    self.fill.backgroundColor = full ? CTSGreen() : (running ? CTSBlue() : [UIColor systemGray3Color]);

    // 视频/音频：进度条直接能拖，拖完就把进度推上去（只看百分比，不管时长）
    BOOL isVideo = [[row[@"type"] description].uppercaseString isEqualToString:@"VIDEO"] ||
                   [[row[@"type"] description].uppercaseString isEqualToString:@"AUDIO"];
    self.seek.hidden = !isVideo;
    self.track.hidden = isVideo;
    if (isVideo) [self.seek setPercent:pct];

    if (full) {
        [self.actBtn setTitle:@"已完成" forState:UIControlStateNormal];
        self.actBtn.backgroundColor = [UIColor clearColor];
        [self.actBtn setTitleColor:CTSGreen() forState:UIControlStateNormal];
        self.actBtn.enabled = NO;
    } else if (running) {
        [self.actBtn setTitle:@"停止" forState:UIControlStateNormal];
        self.actBtn.backgroundColor = [UIColor colorWithRed:0.20 green:0.52 blue:0.96 alpha:0.12];
        [self.actBtn setTitleColor:CTSBlue() forState:UIControlStateNormal];
        self.actBtn.enabled = YES;
    } else {
        [self.actBtn setTitle:@"开始学习" forState:UIControlStateNormal];
        self.actBtn.backgroundColor = [UIColor colorWithRed:0.13 green:0.72 blue:0.42 alpha:0.14];
        [self.actBtn setTitleColor:CTSGreen() forState:UIControlStateNormal];
        self.actBtn.enabled = YES;
    }
    [self setNeedsLayout];
}

- (void)tapped {
    if (self.onToggle) self.onToggle(self.rid, self.running);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;

    self.name.frame = CGRectMake(16, 8, w - 16 - 16, 18);
    self.pctLab.frame = CGRectMake(w - 16 - 70, 8, 70, 18);
    self.chip.frame = CGRectMake(16, 34, 44, 16);
    self.actBtn.frame = CGRectMake(w - 16 - 76, 30, 76, 26);
    CGFloat trackX = 16 + 44 + 8;
    self.track.frame = CGRectMake(trackX, 40, w - trackX - 16 - 86, 4);
    self.seek.frame = CGRectMake(trackX - 7, 26, w - trackX - 16 - 86 + 14, 28);
    CGFloat fw = self.track.bounds.size.width * MAX(0.0, MIN(1.0, self.pct / 100.0));
    self.fill.frame = CGRectMake(0, 0, fw, 4);
}

@end

#pragma mark - 面板

@interface CTSPanel : UIViewController <UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UITableView *table;
@property (nonatomic, strong) UILabel *summary;
@property (nonatomic, strong) UIView *sheet;
@property (nonatomic, strong) UIVisualEffectView *glass;
@property (nonatomic, strong) NSArray<NSDictionary *> *rows;
@property (nonatomic, strong) NSTimer *tick;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *closeButton;


@property (nonatomic, strong) UIView *hairline;
@property (nonatomic, strong) UIButton *btnAll;
@property (nonatomic, strong) UIButton *btnRefresh;
@property (nonatomic, strong) UIButton *btnStop;
@property (nonatomic, strong) UIButton *btnClear;
- (void)doClearCompleted;
@property (nonatomic, strong) UIView *dragArea;
@property (nonatomic, strong) UIView *menuOverlay;
@property (nonatomic, strong) UIView *menuCard;
@property (nonatomic, assign) BOOL placed;
- (void)animateIn;
- (void)animateOut:(void (^)(void))done;
- (void)doClearMenu;
- (void)menuClearCompleted;
- (void)menuClearAll;
- (void)hideClearMenu;
- (void)panelDrag:(UILongPressGestureRecognizer *)g;
- (void)reload;
- (void)doClose;
- (void)doAll;
- (void)doRefresh;
- (void)doStop;
@end


@implementation CTSPanel

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    // 外层只负责阴影，内层是一块毛玻璃卡片
    UIView *sheet = [UIView new];
    sheet.backgroundColor = [UIColor clearColor];
    sheet.layer.shadowColor = [UIColor blackColor].CGColor;
    sheet.layer.shadowOpacity = 0.22;
    sheet.layer.shadowRadius = 26;
    sheet.layer.shadowOffset = CGSizeMake(0, 12);
    [self.view addSubview:sheet];
    self.sheet = sheet;

    UIVisualEffectView *glass = CTSGlass(sheet);
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.glass = glass;
    UIView *host = glass.contentView;

    UILabel *title = [UILabel new];
    title.text = @"学时加速";
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    title.textColor = CTSInk();
    [host addSubview:title];
    self.titleLabel = title;

    UILabel *summary = [UILabel new];
    summary.font = [UIFont systemFontOfSize:12];
    summary.textColor = CTSSub();
    summary.numberOfLines = 1;
    [host addSubview:summary];
    self.summary = summary;

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(doClose) forControlEvents:UIControlEventTouchUpInside];
    [host addSubview:close];
    self.closeButton = close;

    UIView *hair = [UIView new];
    hair.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.16];
    [host addSubview:hair];
    self.hairline = hair;

    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    table.dataSource = self;
    table.delegate = self;
    table.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    table.separatorColor = [UIColor colorWithWhite:0.5 alpha:0.12];
    table.backgroundColor = [UIColor clearColor];
    table.rowHeight = 64;
    table.tableFooterView = [UIView new];
    table.showsVerticalScrollIndicator = NO;
    [host addSubview:table];
    self.table = table;

    // 顶部拖动区（透明，盖在标题上）
    UIView *dragArea = [UIView new];
    dragArea.backgroundColor = [UIColor clearColor];
    [host addSubview:dragArea];
    self.dragArea = dragArea;

    UILongPressGestureRecognizer *pdrag =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(panelDrag:)];
    pdrag.minimumPressDuration = 0.15;
    pdrag.cancelsTouchesInView = NO;
    [dragArea addGestureRecognizer:pdrag];

    UIButton *all = CTSPillButton(@"全章续学", CTSBlue(), self, @selector(doAll));
    UIButton *ref = CTSPillButton(@"刷新进度", CTSBlue(), self, @selector(doRefresh));
    UIButton *clear = CTSPillButton(@"清空", [UIColor systemOrangeColor], self, @selector(doClearMenu));
    UIButton *stop = CTSPillButton(@"停止", [UIColor systemRedColor], self, @selector(doStop));
    [host addSubview:all];
    [host addSubview:ref];
    [host addSubview:clear];
    [host addSubview:stop];
    self.btnAll = all;
    self.btnRefresh = ref;
    self.btnClear = clear;
    self.btnStop = stop;

    [host bringSubviewToFront:dragArea];
    [host bringSubviewToFront:self.closeButton];

    __weak typeof(self) ws = self;
    self.tick = [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *tt) {
        [ws reload];
    }];

    [[CTSSkipEngine shared] refreshProgress];
    [self reload];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.menuOverlay) [self hideClearMenu];
    CGRect b = self.view.bounds;
    CGFloat W = MIN(b.size.width - 28, 420);
    CGFloat H = MIN(b.size.height - 150, 560);

    if (!self.placed) {
        self.placed = YES;
        self.sheet.frame = CGRectMake((b.size.width - W) / 2, (b.size.height - H) / 2, W, H);
    } else {
        CGRect f = self.sheet.frame;
        f.size = CGSizeMake(W, H);
        f.origin.x = MAX(8, MIN(b.size.width - W - 8, f.origin.x));
        f.origin.y = MAX(44, MIN(b.size.height - H - 34, f.origin.y));
        self.sheet.frame = f;
    }
    self.glass.frame = self.sheet.bounds;

    CGFloat pad = 16;
    self.titleLabel.frame = CGRectMake(pad, 16, W - pad * 2 - 52, 22);
    self.closeButton.frame = CGRectMake(W - pad - 48, 15, 48, 24);
    self.summary.frame = CGRectMake(pad, 40, W - pad * 2, 16);
    self.hairline.frame = CGRectMake(0, 64, W, 0.5);
    self.dragArea.frame = CGRectMake(0, 0, W, 64);

    CGFloat barY = H - 56;
    CGFloat barH = 42;
    CGFloat gap = 6;
    CGFloat bw = (W - pad * 2 - gap * 3) / 4;
    self.btnAll.frame = CGRectMake(pad, barY, bw, barH);
    self.btnRefresh.frame = CGRectMake(pad + bw + gap, barY, bw, barH);
    self.btnClear.frame = CGRectMake(pad + (bw + gap) * 2, barY, bw, barH);
    self.btnStop.frame = CGRectMake(pad + (bw + gap) * 3, barY, bw, barH);

    self.table.frame = CGRectMake(0, 64.5, W, barY - 64.5 - 8);

    if (gCTSPanelWin) ((CTSPassWindow *)gCTSPanelWin).cardView = self.sheet;
}

#pragma mark 弹出 / 收起动画

- (void)animateIn {
    self.sheet.transform = CGAffineTransformMakeScale(0.86, 0.86);
    self.sheet.alpha = 0;
    self.sheet.layer.shadowOpacity = 0;
    __weak typeof(self) ws = self;
    CTSSpring(0.62, 0.74, 0.9, ^{
        __strong typeof(ws) self = ws;
        if (!self) return;
        self.sheet.transform = CGAffineTransformIdentity;
        self.sheet.alpha = 1;
        self.sheet.layer.shadowOpacity = 0.22;
    }, nil);
}

- (void)animateOut:(void (^)(void))done {
    __weak typeof(self) ws = self;
    CTSSpring(0.26, 1.0, 0.3, ^{
        __strong typeof(ws) self = ws;
        if (!self) return;
        self.sheet.transform = CGAffineTransformMakeScale(0.9, 0.9);
        self.sheet.alpha = 0;
        self.sheet.layer.shadowOpacity = 0;
    }, ^(BOOL finished) {
        __strong typeof(ws) self = ws;
        if (self) {
            self.sheet.transform = CGAffineTransformIdentity;
            self.sheet.alpha = 1;
        }
        if (done) done();
    });
}

- (void)panelDrag:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateChanged && g.state != UIGestureRecognizerStateBegan) return;
    CGPoint d = [g translationInView:self.view];
    [g setTranslation:CGPointZero inView:self.view];

    CGRect f = self.sheet.frame;
    f.origin.x += d.x;
    f.origin.y += d.y;

    CGRect b = self.view.bounds;
    f.origin.x = MAX(8, MIN(b.size.width - f.size.width - 8, f.origin.x));
    f.origin.y = MAX(44, MIN(b.size.height - f.size.height - 34, f.origin.y));
    self.sheet.frame = f;
    self.glass.frame = self.sheet.bounds;
}

- (void)dealloc { [self.tick invalidate]; }

- (void)doClose {
    if (self.menuOverlay) [self hideClearMenu];
    [self animateOut:^{
        gCTSPanelWin.hidden = YES;
    }];
}

- (void)doAll {
    CTSSkipEngine *e = [CTSSkipEngine shared];
    __weak typeof(self) ws = self;

    [e autoCompleteSection];
    [e refreshProgress];
    [self reload];

    [e discoverResourcesWithCompletion:^(NSInteger found) {
        CTSSkipEngine *ee = [CTSSkipEngine shared];
        [ee autoCompleteSection];
        [ee refreshProgress];
        [ws reload];
    }];
}

- (void)doRefresh {
    [[CTSSkipEngine shared] refreshProgress];
    [self reload];
}

// 清空菜单：只清已完成 / 全部清空
- (void)doClearMenu {
    if (self.menuOverlay) { [self hideClearMenu]; return; }

    UIView *host = self.glass.contentView;
    CGRect b = host.bounds;
    if (b.size.width < 100) return;

    // 遮罩（在卡片内部，所以点得到）
    UIView *overlay = [[UIView alloc] initWithFrame:b];
    overlay.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.26];
    overlay.alpha = 0;
    [host addSubview:overlay];
    self.menuOverlay = overlay;

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(hideClearMenu)];
    tap.delegate = self;
    [overlay addGestureRecognizer:tap];

    // 菜单卡片（再叠一层毛玻璃，和面板同风格）
    CGFloat mw = b.size.width - 40;
    CGFloat headH = 46;
    CGFloat rowH = 50;
    CGFloat mh = headH + rowH * 2 + 12;
    CGRect mf = CGRectMake(20, b.size.height - mh - 16, mw, mh);

    UIVisualEffectView *menu = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    menu.frame = mf;
    menu.layer.cornerRadius = 16;
    menu.layer.cornerCurve = kCACornerCurveContinuous;
    menu.clipsToBounds = YES;
    menu.layer.borderWidth = 0.5;
    menu.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;
    [overlay addSubview:menu];
    self.menuCard = menu;
    UIView *mc = menu.contentView;

    UILabel *head = [UILabel new];
    head.text = @"清空面板";
    head.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    head.textColor = CTSSub();
    head.textAlignment = NSTextAlignmentCenter;
    head.frame = CGRectMake(0, 10, mw, 18);
    [mc addSubview:head];

    UILabel *tip = [UILabel new];
    tip.text = @"只影响这里的显示与队列，不改服务端学时";
    tip.font = [UIFont systemFontOfSize:10];
    tip.textColor = CTSSub();
    tip.textAlignment = NSTextAlignmentCenter;
    tip.frame = CGRectMake(8, 28, mw - 16, 14);
    [mc addSubview:tip];

    UIView *hair = [UIView new];
    hair.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    hair.frame = CGRectMake(0, headH - 0.5, mw, 0.5);
    [mc addSubview:hair];

    UIButton *done = [UIButton buttonWithType:UIButtonTypeSystem];
    [done setTitle:@"只清空已完成" forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    done.frame = CGRectMake(0, headH, mw, rowH);
    [done addTarget:self action:@selector(menuClearCompleted) forControlEvents:UIControlEventTouchUpInside];
    [mc addSubview:done];

    UIView *hair2 = [UIView new];
    hair2.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.18];
    hair2.frame = CGRectMake(16, headH + rowH, mw - 32, 0.5);
    [mc addSubview:hair2];

    UIButton *all = [UIButton buttonWithType:UIButtonTypeSystem];
    [all setTitle:@"清空全部" forState:UIControlStateNormal];
    all.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    all.tintColor = [UIColor systemRedColor];
    all.frame = CGRectMake(0, headH + rowH + 0.5, mw, rowH);
    [all addTarget:self action:@selector(menuClearAll) forControlEvents:UIControlEventTouchUpInside];
    [mc addSubview:all];

    // 弹簧：从下方弹起
    overlay.alpha = 0;
    menu.transform = CGAffineTransformMakeTranslation(0, 26);
    CTSSpring(0.5, 0.78, 0.9, ^{
        overlay.alpha = 1;
        menu.transform = CGAffineTransformIdentity;
    }, nil);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if (self.menuCard && [touch.view isDescendantOfView:self.menuCard]) return NO;
    return YES;
}

- (void)menuClearCompleted {
    [[CTSSkipEngine shared] clearCompleted];
    [self hideClearMenu];
    [self reload];
}

- (void)menuClearAll {
    [[CTSSkipEngine shared] stopAuto];
    [[CTSSkipEngine shared] clearAll];
    [self hideClearMenu];
    [self reload];
}

- (void)hideClearMenu {
    UIView *overlay = self.menuOverlay;
    UIVisualEffectView *menu = self.menuCard;
    if (!overlay) return;
    self.menuOverlay = nil;
    self.menuCard = nil;
    CTSSpring(0.24, 1.0, 0.2, ^{
        overlay.alpha = 0;
        menu.transform = CGAffineTransformMakeTranslation(0, 18);
    }, ^(BOOL finished) {
        [overlay removeFromSuperview];
    });
}

- (void)doClearCompleted {
    [[CTSSkipEngine shared] clearCompleted];
    [self reload];
}

- (void)doStop {
    [[CTSSkipEngine shared] stopAuto];
    [self reload];
}

- (void)reload {
    CTSSkipEngine *e = [CTSSkipEngine shared];
    self.rows = [e progressSnapshot];

    NSUInteger done = 0;
    for (NSDictionary *r in self.rows) if ([r[@"full"] boolValue]) done += 1;
    NSInteger running = e.activeSessionCount;

    NSString *txt = self.rows.count
        ? [NSString stringWithFormat:@"已完成 %lu/%lu · 续学中 %ld",
           (unsigned long)done, (unsigned long)self.rows.count, (long)running]
        : @"展开一次章节，这里会列出每一份的进度";
    self.summary.text = txt;
    [self.table reloadData];
}

#pragma mark 表格

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cid = @"cts-row";
    CTSRowCell *cell = [tableView dequeueReusableCellWithIdentifier:cid];
    if (!cell) cell = [[CTSRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cid];
    __weak typeof(self) ws = self;
    cell.onSeek = ^(NSString *rid, double pct) {
        [[CTSSkipEngine shared] seekVideo:rid percent:pct];
        [ws reload];
    };
    cell.onToggle = ^(NSString *rid, BOOL running) {
        CTSSkipEngine *e = [CTSSkipEngine shared];
        if (running) [e stopResource:rid];
        else [e autoCompleteResource:rid];
        [ws reload];
    };
    [cell applyRow:self.rows[indexPath.row] index:indexPath.row];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

@end

#pragma mark - 悬浮球 + 手势

@interface CTSHost : NSObject
- (void)twoFingerLong:(UILongPressGestureRecognizer *)g;
- (void)twoFingerDouble:(UITapGestureRecognizer *)g;
- (void)ballTapped;
- (void)ballDrag:(UILongPressGestureRecognizer *)g;
@end

@class CTSBall;

// 小球本体：自己画圆，不依赖 cornerRadius 的时序
@interface CTSBall : UIButton
@end
@implementation CTSBall
- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.width / 2;
}
@end

static UIWindowScene *CTSActiveScene(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class] &&
            s.activationState == UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
    }
    return nil;
}

static UIWindow *CTSFrontWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)s;
        if (ws.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ws.windows) {
            if (w == gCTSPanelWin || w == gCTSBallWin) continue;
            if (w.isKeyWindow) return w;
        }
        for (UIWindow *w in ws.windows) {
            if (w == gCTSPanelWin || w == gCTSBallWin) continue;
            if (w.rootViewController) return w;
        }
    }
    return nil;
}

// ---------------- 小球 ----------------

static void CTSSaveBallPos(CGRect f) {
    [[NSUserDefaults standardUserDefaults] setObject:@[@(f.origin.x), @(f.origin.y)]
                                              forKey:@"cts_ball_pos"];
}

static CGRect CTSLoadBallPos(CGSize screen) {
    CGFloat d = 46;
    NSArray *a = [[NSUserDefaults standardUserDefaults] objectForKey:@"cts_ball_pos"];
    if (a.count == 2) {
        CGFloat x = [a[0] doubleValue], y = [a[1] doubleValue];
        x = MAX(4, MIN(screen.width - d - 4, x));
        y = MAX(30, MIN(screen.height - d - 40, y));
        return CGRectMake(x, y, d, d);
    }
    return CGRectMake(screen.width - d - 10, screen.height * 0.42, d, d);
}

static void CTSSetBallVisible(BOOL visible) {
    if (!visible) {
        if (gCTSBallWin) gCTSBallWin.hidden = YES;
        return;
    }
    UIWindowScene *scene = CTSActiveScene();
    if (!scene) return;
    CGRect bounds = scene.coordinateSpace.bounds;

    if (!gCTSBallWin) {
        CGFloat d = 46;
        CGRect f = CTSLoadBallPos(bounds.size);

        gCTSBallWin = [[CTSPassWindow alloc] initWithWindowScene:scene];
        gCTSBallWin.windowLevel = UIWindowLevelAlert + 2;
        gCTSBallWin.backgroundColor = [UIColor clearColor];
        gCTSBallWin.frame = f;
        UIViewController *vc = [UIViewController new];
        vc.view.backgroundColor = [UIColor clearColor];
        gCTSBallWin.rootViewController = vc;

        CTSBall *ball = [CTSBall buttonWithType:UIButtonTypeCustom];
        ball.frame = CGRectMake(0, 0, d, d);
        ball.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];

        // 毛玻璃内核（不吃手势）
        UIVisualEffectView *blur =
            [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial]];
        blur.frame = ball.bounds;
        blur.layer.cornerRadius = d / 2.0;
        blur.clipsToBounds = YES;
        blur.userInteractionEnabled = NO;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [ball insertSubview:blur atIndex:0];

        // 绿色氛围光 + 高光边
        UIView *tintView = [[UIView alloc] initWithFrame:ball.bounds];
        tintView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        tintView.backgroundColor = [CTSGreen() colorWithAlphaComponent:0.28];
        tintView.layer.cornerRadius = d / 2.0;
        tintView.clipsToBounds = YES;
        tintView.userInteractionEnabled = NO;
        [ball insertSubview:tintView aboveSubview:blur];

        ball.layer.borderWidth = 0.8;
        ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.45].CGColor;
        ball.layer.shadowColor = CTSGreen().CGColor;
        ball.layer.shadowOpacity = 0.35;
        ball.layer.shadowRadius = 10;
        ball.layer.shadowOffset = CGSizeMake(0, 4);

        [ball setTitle:@"学" forState:UIControlStateNormal];
        [ball setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        ball.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
        [ball addTarget:gCTSHost action:@selector(ballTapped) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *drag =
            [[UILongPressGestureRecognizer alloc] initWithTarget:gCTSHost action:@selector(ballDrag:)];
        drag.minimumPressDuration = 0.15;
        drag.cancelsTouchesInView = NO;
        [ball addGestureRecognizer:drag];

        [vc.view addSubview:ball];
        ((CTSPassWindow *)gCTSBallWin).cardView = ball;

        // 弹簧登场
        ball.transform = CGAffineTransformMakeScale(0.5, 0.5);
        ball.alpha = 0;
        CTSSpring(0.68, 0.58, 1.1, ^{
            ball.transform = CGAffineTransformIdentity;
            ball.alpha = 1;
        }, nil);
    } else {
        gCTSBallWin.hidden = NO;
        UIView *ball = gCTSBallWin.rootViewController.view.subviews.firstObject;
        ball.transform = CGAffineTransformMakeScale(0.6, 0.6);
        ball.alpha = 0;
        CTSSpring(0.6, 0.62, 1.0, ^{
            ball.transform = CGAffineTransformIdentity;
            ball.alpha = 1;
        }, nil);
    }
}

// ---------------- 面板 ----------------

static void CTSShowPanel(void) {
    UIWindowScene *scene = CTSActiveScene();
    if (!scene) return;
    if (!gCTSPanelWin) {
        gCTSPanelWin = [[CTSPassWindow alloc] initWithWindowScene:scene];
        gCTSPanelWin.windowLevel = UIWindowLevelAlert + 3;
        gCTSPanelWin.backgroundColor = [UIColor clearColor];
        gCTSPanelWin.rootViewController = [CTSPanel new];
        gCTSPanel = (CTSPanel *)gCTSPanelWin.rootViewController;
        [(CTSPassWindow *)gCTSPanelWin setCardView:gCTSPanel.sheet];
    }
    gCTSPanelWin.frame = scene.coordinateSpace.bounds;
    gCTSPanelWin.hidden = NO;
    [gCTSPanel.view setNeedsLayout];
    [gCTSPanel.view layoutIfNeeded];
    [(CTSPassWindow *)gCTSPanelWin setCardView:gCTSPanel.sheet];
    [gCTSPanel reload];
    [gCTSPanel animateIn];                                          // 苹果弹簧弹出
    [[CTSSkipEngine shared] discoverResourcesWithCompletion:nil];   // 自动拉全班资源，不用一份份点开
}

static void CTSHidePanel(void) {
    if (gCTSPanel) [gCTSPanel doClose];   // doClose 内部已经是弹簧收起
}

// 全部收起：球和面板都不留，回到"进 App 什么都没有"
static void CTSHideEverything(void) {
    CTSHidePanel();
    CTSSetBallVisible(NO);
}

static void CTSShowBall(void) {
    UIWindowScene *scene = CTSActiveScene();
    if (!scene) return;
    if (gCTSBallWin && !gCTSBallWin.hidden) {
        CTSHideEverything();
        return;
    }
    CTSSetBallVisible(YES);
}

// ---------------- 手势安装 ----------------

// 双指长按 = 全部收起；双指双击 = 呼出/收起小球。单指操作完全不受影响
static void CTSInstallGesture(void) {
    UIWindow *w = CTSFrontWindow();
    UIView *host = w.rootViewController.view;
    if (!host) return;
    if (objc_getAssociatedObject(host, kCTSGestureKey)) return;

    UILongPressGestureRecognizer *lp =
        [[UILongPressGestureRecognizer alloc] initWithTarget:gCTSHost action:@selector(twoFingerLong:)];
    lp.numberOfTouchesRequired = 2;
    lp.minimumPressDuration = 0.6;
    lp.cancelsTouchesInView = NO;
    [host addGestureRecognizer:lp];

    UITapGestureRecognizer *dt =
        [[UITapGestureRecognizer alloc] initWithTarget:gCTSHost action:@selector(twoFingerDouble:)];
    dt.numberOfTouchesRequired = 2;
    dt.numberOfTapsRequired = 2;
    dt.cancelsTouchesInView = NO;
    [host addGestureRecognizer:dt];

    objc_setAssociatedObject(host, kCTSGestureKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CTSLogLine(@"双指手势已挂到主窗口");
}

@implementation CTSHost

// 双指双击：唤出小球；已经显示就收起
- (void)twoFingerDouble:(UITapGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    dispatch_async(dispatch_get_main_queue(), ^{ CTSShowBall(); });
}

// 双指长按：全部收起（球 + 面板）
- (void)twoFingerLong:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ((gCTSBallWin && !gCTSBallWin.hidden) || (gCTSPanelWin && !gCTSPanelWin.hidden)) {
            CTSHideEverything();
        } else {
            CTSSetBallVisible(YES);   // 什么都没有的时候，双指长按也能唤出来
        }
    });
}

// 点球：开/关面板
- (void)ballTapped {
    UIView *ball = gCTSBallWin.rootViewController.view.subviews.firstObject;
    if (ball) {
        // 按下回缩 → 弹回，再开面板，手感更"iOS"
        CTSSpring(0.18, 0.9, 0, ^{
            ball.transform = CGAffineTransformMakeScale(0.86, 0.86);
        }, ^(BOOL f) {
            CTSSpring(0.5, 0.55, 1.4, ^{
                ball.transform = CGAffineTransformIdentity;
            }, nil);
        });
    }
    if (gCTSPanelWin && !gCTSPanelWin.hidden) {
        CTSHidePanel();
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ CTSShowPanel(); });
    }
}

// 长按球后拖动（窗口会跟着动，所以用绝对坐标算，不然会抖）
- (void)ballDrag:(UILongPressGestureRecognizer *)g {
    UIWindow *win = gCTSBallWin;
    if (!win) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        gCTSBallGrab = [g locationInView:win];      // 手指落在球上的哪一点
        return;
    }
    if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint p = [g locationInView:win];
        CGPoint absPoint = CGPointMake(win.frame.origin.x + p.x, win.frame.origin.y + p.y);
        CGRect f = win.frame;
        f.origin.x = absPoint.x - gCTSBallGrab.x;
        f.origin.y = absPoint.y - gCTSBallGrab.y;

        UIWindowScene *scene = CTSActiveScene();
        if (scene) {
            CGRect b = scene.coordinateSpace.bounds;
            f.origin.x = MAX(4, MIN(b.size.width - f.size.width - 4, f.origin.x));
            f.origin.y = MAX(30, MIN(b.size.height - f.size.height - 40, f.origin.y));
        }
        win.frame = f;
        return;
    }
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        CTSSaveBallPos(win.frame);
    }
}

@end

#pragma mark - 请求体工具

static NSData *CTSRequestBody(NSURLRequest *request) {
    if (request.HTTPBody.length) return request.HTTPBody;
    NSInputStream *stream = request.HTTPBodyStream;
    if (!stream) return nil;
    [stream open];
    NSMutableData *buf = [NSMutableData data];
    uint8_t chunk[4096];
    while (stream.hasBytesAvailable) {
        NSInteger n = [stream read:chunk maxLength:sizeof(chunk)];
        if (n <= 0) break;
        [buf appendBytes:chunk length:(NSUInteger)n];
    }
    [stream close];
    return buf.length ? buf : nil;
}

// 把 App 自己发出的上报里偏小的 data 抬到 125 秒（超过 2 分钟门槛），
// 不重发请求，只改请求体，避免风控。
// App 自己的 submits-resource 是唯一"服务端愿意接受"的那一次（session 是它的）。
// 文档那条已经证实改不动（改 token 就回"业务繁忙"，服务端验签），这里只剩视频：
// 把偏小的 data 抬到 125s，让服务端认到 2 分钟。
static NSURLRequest *CTSFixSubmitRequest(NSURLRequest *req) {
    NSString *path = req.URL.path ?: @"";
    if (!([path containsString:@"/submits-resource"] || [path containsString:@"/time/submit"])) return req;
    if ([req valueForHTTPHeaderField:@"X-CTS-Bypass"]) return req;

    NSData *body = CTSRequestBody(req);
    if (!body.length) return req;
    id j = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if (![j isKindOfClass:NSDictionary.class]) return req;

    NSMutableDictionary *d = [j mutableCopy];
    BOOL changed = NO;

    // 视频：App 自己那次上报只带 {mode, activityId, activityEnrollmentId, data:"秒"}，
    // 没有 id 也没有 token——这才是服务端认的形状。这里只把 data 改成整段时长。
    if ([path containsString:@"/time/submit"]) {
        double dur = [[CTSSkipEngine shared] durationForCurrentVideoOrDefault:7200];
        NSString *val = [NSString stringWithFormat:@"%.1f", dur];
        id old = d[@"data"];
        if (![val isEqual:old]) {
            d[@"data"] = val;
            changed = YES;
            CTSLogLine(@"✎ 视频上报 data %@ -> %@（整段时长）", old ?: @"无", val);
        }
    } else {
        // 文档/课程页用的是 submits-resource，data 是"已看秒数"，同样抬到整段
        id data = d[@"data"];
        if ([data isKindOfClass:NSNumber.class] || [data isKindOfClass:NSString.class]) {
            double v = [data doubleValue];
            if (v < 120) {
                double dur = [[CTSSkipEngine shared] durationForCurrentVideoOrDefault:7200];
                NSString *val = [NSString stringWithFormat:@"%.1f", dur];
                d[@"data"] = val;
                changed = YES;
                CTSLogLine(@"✎ 上报 data %@ -> %@（整段时长）", @(v), val);
            }
        }
    }

    if (!changed) return req;
    NSData *nb = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!nb) return req;
    NSMutableURLRequest *m = [req mutableCopy];
    m.HTTPBodyStream = nil;
    m.HTTPBody = nb;
    return m;
}

static void CTSMaybeRecordTraining(NSURLRequest *req) {
    NSString *path = req.URL.path ?: @"";
    if (![path containsString:@"/training/content/list"] && ![path containsString:@"/training/detail"]) return;
    NSData *d = CTSRequestBody(req);
    if (!d.length) return;
    id j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if (![j isKindOfClass:NSDictionary.class]) return;
    [[CTSSkipEngine shared] noteTrainingContext:path body:j headers:req.allHTTPHeaderFields];
}

static void CTSMaybeRecordSection(NSURLRequest *req) {
    NSString *path = req.URL.path ?: @"";
    if (![path containsString:@"/section-detail"]) return;
    NSData *d = CTSRequestBody(req);   // uni.request 的 body 可能挂在 HTTPBodyStream 上
    if (!d.length) return;
    id j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    if ([j isKindOfClass:NSDictionary.class]) {
        [[CTSSkipEngine shared] noteSectionRequest:path body:j baseURL:req.URL
                                          headers:req.allHTTPHeaderFields];
    }
}

static NSString *CTSBodyBrief(NSURLRequest *req) {
    NSData *d = req.HTTPBody;
    if (!d.length) return @"";
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (!s) return [NSString stringWithFormat:@"<%luB>", (unsigned long)d.length];
    if (s.length > 500) s = [[s substringToIndex:500] stringByAppendingString:@"…"];
    return s;
}

static NSString *CTSBrief(NSData *data, NSUInteger limit) {
    if (!data.length) return @"(空)";
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    NSString *s = nil;
    if ([json isKindOfClass:NSDictionary.class] || [json isKindOfClass:NSArray.class]) {
        id code = [json isKindOfClass:NSDictionary.class] ? ((NSDictionary *)json)[@"code"] : nil;
        id msg = [json isKindOfClass:NSDictionary.class] ? (((NSDictionary *)json)[@"message"] ?: ((NSDictionary *)json)[@"msg"]) : nil;
        s = [NSString stringWithFormat:@"code=%@ msg=%@ body=%@", code, msg, json];
    } else {
        s = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    if (!s) s = [NSString stringWithFormat:@"<%lu bytes>", (unsigned long)data.length];
    if (s.length > limit) s = [[s substringToIndex:limit] stringByAppendingString:@"…"];
    return s;
}

#pragma mark - 拦截协议

@interface CTSSkipProtocol : NSURLProtocol
@property (nonatomic, strong) NSURLSessionDataTask *task;
@end

@implementation CTSSkipProtocol

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if (![request.URL.scheme.lowercaseString hasPrefix:@"http"]) return NO;
    if ([request valueForHTTPHeaderField:kCTSBypass] != nil) return NO;

    // 只接管"打开资源"这一条：需要读它的 learningToken。
    // 其它请求一律放行，避免重放导致后端 500。
    NSString *path = request.URL.path ?: @"";
    if ([path containsString:@"/activity-resource/open-resource"]) return YES;
    if ([path containsString:@"/learn/attendance/time/open"]) return YES;
    return NO;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }

- (void)startLoading {
    gCTSHits++;

    NSMutableURLRequest *req = [self.request mutableCopy];
    [req setValue:@"1" forHTTPHeaderField:kCTSBypass];

    NSString *path = self.request.URL.path ?: @"";
    NSString *method = self.request.HTTPMethod ?: @"GET";
    NSData *body = CTSRequestBody(self.request);
    req.HTTPBodyStream = nil;
    if (body) req.HTTPBody = body;

    NSString *bodyStr = body.length ? CTSBrief(body, 300) : @"";
    CTSLogLine(@"→ %@ %@  %@", method, path, bodyStr);

    // 记录章节请求，供"100%"按钮回查百分比
    if ([path containsString:@"/section-detail"] && body.length) {
        id sb = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if ([sb isKindOfClass:NSDictionary.class]) {
            [[CTSSkipEngine shared] noteSectionRequest:path body:sb baseURL:self.request.URL
                                              headers:self.request.allHTTPHeaderFields];
        }
    }

    // 出站提交：记下 App 自己的 payload 作为复刻模板
    if ([path containsString:@"/submit"] && body.length) {
        id jb = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if ([jb isKindOfClass:NSDictionary.class]) {
            [[CTSSkipEngine shared] noteSubmitTemplate:jb forPath:path];
            CTSLogLine(@"✔ 已记录提交模板 %@", path);
        }
    }
    [[CTSSkipEngine shared] noteBaseURL:self.request.URL];

    NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration defaultSessionConfiguration];
    cfg.timeoutIntervalForRequest = 25;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:cfg];

    __weak typeof(self) weakSelf = self;
    self.task = [session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) {
            CTSLogLine(@"← ERR %@ %@", path, error.localizedDescription);
            [strongSelf.client URLProtocol:strongSelf didFailWithError:error];
            return;
        }
        NSInteger code = [(NSHTTPURLResponse *)response statusCode];
        CTSLogLine(@"← %ld %@  %@", (long)code, path, CTSBrief(data, 400));
        [strongSelf handlePayload:data request:req body:body path:path];
        [strongSelf.client URLProtocol:strongSelf didReceiveResponse:response
                    cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        if (data.length) [strongSelf.client URLProtocol:strongSelf didLoadData:data];
        [strongSelf.client URLProtocolDidFinishLoading:strongSelf];
    }];
    [self.task resume];
}

- (void)stopLoading { [self.task cancel]; self.task = nil; }

- (void)handlePayload:(NSData *)data request:(NSURLRequest *)request body:(NSData *)body path:(NSString *)path {
    if (!data.length) return;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (!json) return;
    [[CTSSkipEngine shared] learnFromJSONObject:json];

    NSDictionary *reqBody = nil;
    if (body.length) {
        id b = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
        if ([b isKindOfClass:NSDictionary.class]) reqBody = b;
    }

    // 任何返回里出现 learningToken，都当成一次 open，立刻补报
    if ([json isKindOfClass:NSDictionary.class]) {
        NSDictionary *dict = (NSDictionary *)json;
        NSDictionary *d = [dict[@"data"] isKindOfClass:NSDictionary.class] ? dict[@"data"] : nil;
        NSString *token = [d[@"learningToken"] description];
        if (token.length && ![token isEqualToString:@"(null)"]) {
            NSString *rid = [reqBody[@"id"] description];
            if (!rid.length && [d[@"resource"] isKindOfClass:NSDictionary.class]) rid = [d[@"resource"][@"id"] description];
            CTSLogLine(@"★ 捕获 learningToken（资源 %@）", rid);
            [[CTSSkipEngine shared] rememberOpen:path body:reqBody baseURL:request.URL headers:request.allHTTPHeaderFields];
            // 只缓存会话，不再自动上报：避免和"100%"按钮重复触发风控
            [[CTSSkipEngine shared] cacheSessionOnly:rid
                                          activityId:[reqBody[@"activityId"] description]
                                activityEnrollmentId:[reqBody[@"activityEnrollmentId"] description]
                                       learningToken:token
                                             extras:d];
            // 类型铁证：走 time/open 的一定是视频，走 open-resource 的是文档
            if ([path containsString:@"/learn/attendance/time/open"]) {
                [[CTSSkipEngine shared] markResource:rid asType:@"VIDEO"];
            } else if ([path containsString:@"/activity-resource/open-resource"]) {
                [[CTSSkipEngine shared] markResource:rid asType:@"DOC"];
            }

            BOOL isDoc = [path containsString:@"open-resource"];
            CTSLogLine(@"%@", isDoc
                       ? @"文档会话已缓存（PDF/课件），点绿色 100% 走文档阶梯"
                       : @"视频会话已缓存，点绿色 100% 按时长记账");
        }
    }

    if ([path containsString:@"/section-detail"]) {
        id d = ((NSDictionary *)json)[@"data"];
        if ([d isKindOfClass:NSArray.class]) {
            [[CTSSkipEngine shared] completeSectionResources:(NSArray *)d
                                                  activityId:[reqBody[@"activityId"] description]
                                                     baseURL:request.URL
                                                     headers:request.allHTTPHeaderFields];
        }
    }
}

@end

#pragma mark - NSURLSession 侧旁路记录

%hook NSURLSession
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request {
    CTSLogLine(@"→(session) %@ %@ %@", request.HTTPMethod ?: @"GET", request.URL.path ?: @"", CTSBodyBrief(request));
    CTSMaybeRecordSection(request);
    CTSMaybeRecordTraining(request);
    return %orig(CTSFixSubmitRequest(request));
}
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                            completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completionHandler {
    CTSLogLine(@"→(session) %@ %@ %@", request.HTTPMethod ?: @"GET", request.URL.path ?: @"", CTSBodyBrief(request));
    CTSMaybeRecordSection(request);
    CTSMaybeRecordTraining(request);
    NSURLRequest *fixed = CTSFixSubmitRequest(request);
    NSString *p = request.URL.path ?: @"";
    // 学习上报的返回码一定要看见：这是唯一能判断"这一发到底记不记账"的东西
    if (completionHandler && ([p containsString:@"/submits-resource"] || [p containsString:@"/time/submit"] ||
                              [p containsString:@"/time/open"] || [p containsString:@"/open-resource"])) {
        void (^wrap)(NSData *, NSURLResponse *, NSError *) = ^(NSData *d, NSURLResponse *r, NSError *e) {
            if (e) {
                CTSLogLine(@"←(submit) ERR %@", e.localizedDescription);
            } else {
                CTSLogLine(@"←(submit) %ld %@", (long)[(NSHTTPURLResponse *)r statusCode], CTSBrief(d, 400));
            }
            completionHandler(d, r, e);
        };
        return %orig(fixed, wrap);
    }
    return %orig(fixed, completionHandler);
}
%end

#pragma mark - 响应旁路记录（不重放，只旁观）

%hook NSJSONSerialization
+ (id)JSONObjectWithData:(NSData *)data options:(NSJSONReadingOptions)opt error:(NSError **)error {
    id obj = %orig;
    if ([obj isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)obj;
        id code = d[@"code"];
        NSString *msg = [d[@"message"] description];
        if (code && [code integerValue] != 200) {
            CTSLogLine(@"← code=%@ msg=%@", code, msg);
        } else {
            NSDictionary *inner = [d[@"data"] isKindOfClass:NSDictionary.class] ? d[@"data"] : nil;
            if (inner[@"learningToken"]) {
                CTSLogLine(@"← 拿到 learningToken，准备补报");
            }
        }
        [[CTSSkipEngine shared] learnFromJSONObject:obj];
    }
    return obj;
}
%end

#pragma mark - 强制注入拦截协议

static void CTSForceProtocol(NSURLSessionConfiguration *cfg) {
    if (!cfg) return;
    NSMutableArray<Class> *m = [NSMutableArray arrayWithObject:[CTSSkipProtocol class]];
    for (Class c in cfg.protocolClasses) {
        if (c != [CTSSkipProtocol class]) [m addObject:c];
    }
    cfg.protocolClasses = m;
}

%hook NSURLSession
+ (NSURLSession *)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration {
    CTSForceProtocol(configuration);
    return %orig;
}
+ (NSURLSession *)sessionWithConfiguration:(NSURLSessionConfiguration *)configuration
                                  delegate:(id)delegate
                             delegateQueue:(NSOperationQueue *)queue {
    CTSForceProtocol(configuration);
    return %orig;
}
%end

%hook NSURLSessionConfiguration
- (void)setProtocolClasses:(NSArray<Class> *)classes {
    NSMutableArray<Class> *m = [NSMutableArray arrayWithObject:[CTSSkipProtocol class]];
    for (Class c in classes) {
        if (c != [CTSSkipProtocol class]) [m addObject:c];
    }
    %orig(m);
}
%end

#pragma mark - WKWebView

static const void *kCTSInjectedKey = &kCTSInjectedKey;

static void CTSAttachUserScript(WKWebViewConfiguration *config) {
    if (!config) return;
    WKUserContentController *ucc = config.userContentController;
    if (!ucc) return;
    if (objc_getAssociatedObject(ucc, kCTSInjectedKey)) return;
    objc_setAssociatedObject(ucc, kCTSInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [ucc addUserScript:[[WKUserScript alloc] initWithSource:[CTSSkipEngine javaScriptPayload]
                                              injectionTime:WKUserScriptInjectionTimeAtDocumentStart
                                           forMainFrameOnly:NO]];
}

%hook WKWebViewConfiguration
- (instancetype)init {
    self = %orig;
    CTSAttachUserScript(self);
    return self;
}
%end

%hook WKWebView
- (instancetype)initWithFrame:(CGRect)frame configuration:(WKWebViewConfiguration *)configuration {
    CTSAttachUserScript(configuration);
    return %orig;
}
%end

#pragma mark - 入口

%ctor {
    @autoreleasepool {
        [NSURLProtocol registerClass:[CTSSkipProtocol class]];

        gCTSHost = [CTSHost new];
        CTSLogLine(@"=== CourseSkip v5.0.1 已注入 %@ ===", [NSBundle mainBundle].bundleIdentifier ?: @"?");

        [CTSSkipEngine shared].diagnosticBlock = ^(NSString *line) {
            CTSLogLine(@"%@", line);
        };

        // 不再有常显悬浮球：每 2 秒确认一次手势挂在当前主窗口上
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            CTSInstallGesture();
        });
        NSTimer *watch = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *timer) {
            CTSInstallGesture();
        }];
        (void)watch;
    }
}
