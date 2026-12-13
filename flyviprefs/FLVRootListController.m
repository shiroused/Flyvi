#import "FLVRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <notify.h>

@implementation FLVRootListController

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    }
    return _specifiers;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self flv_installHeader];
}

- (void)flv_installHeader {
    NSBundle *bundle = [NSBundle bundleForClass:[self class]];
    UIImage *logo = [UIImage imageNamed:@"logo" inBundle:bundle compatibleWithTraitCollection:nil];

    CGFloat width = self.table.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 170)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;

    UIImageView *logoView = [[UIImageView alloc] initWithImage:logo];
    logoView.frame = CGRectMake((width - 76) / 2.0, 22, 76, 76);
    logoView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    logoView.contentMode = UIViewContentModeScaleAspectFill;
    logoView.clipsToBounds = YES;
    logoView.layer.cornerRadius = 18.0;
    if (@available(iOS 13.0, *)) logoView.layer.cornerCurve = kCACornerCurveContinuous;
    [header addSubview:logoView];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, 104, width, 34)];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    title.text = @"Flyvi";
    title.textAlignment = NSTextAlignmentCenter;
    title.font = [UIFont systemFontOfSize:30 weight:UIFontWeightBold];
    if (@available(iOS 13.0, *)) title.textColor = [UIColor labelColor];
    [header addSubview:title];

    UILabel *subtitle = [[UILabel alloc] initWithFrame:CGRectMake(0, 138, width, 20)];
    subtitle.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    subtitle.text = @"Gestures · Temperature · Low Power";
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    if (@available(iOS 13.0, *)) subtitle.textColor = [UIColor secondaryLabelColor];
    [header addSubview:subtitle];

    self.table.tableHeaderView = header;
}

- (void)respring {
    notify_post("com.flyvi.tweak/respring");
}

@end
