//
//  DSWPanel.h —— 注入到目标 App 后显示的唯一界面
//
#import <UIKit/UIKit.h>
@interface DSWPanel : NSObject
+ (instancetype)shared;
/// 返回 YES 表示面板已显示（或已经显示过），NO 表示场景还没就绪、可以重试。
- (BOOL)showIfNeeded;
@end
