//
//  DSWPanel.h —— 注入到目标 App 后显示的唯一界面
//
#import <UIKit/UIKit.h>
@interface DSWPanel : NSObject
+ (instancetype)shared;
- (void)showIfNeeded;
@end
