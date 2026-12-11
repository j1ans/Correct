#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import "../CRRegions.h"

@interface CRRootController : PSListController
@end
@implementation CRRootController
- (NSArray *)specifiers {
    if (!_specifiers) _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
    return _specifiers;
}
@end

@interface CRRegionOrderController : PSViewController <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) NSMutableArray<NSString *> *order;
@property (nonatomic, strong) NSDictionary *regions;
@end

@implementation CRRegionOrderController
- (void)loadView {
    self.title = self.specifier.name;
    NSString *key = [self.specifier propertyForKey:@"key"];
    self.order = [CROrder(key,[self readPreferenceValue:self.specifier]) mutableCopy];
    self.regions = @{@"cn":@"中国大陆（简体）", @"hk":@"中国香港（繁体）", @"tw":@"中国台湾（繁体）",
                     @"us":@"美国", @"jp":@"日本", @"kr":@"韩国", @"original":@"保留原名"};
    UITableView *table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    table.dataSource = self;
    table.delegate = self;
    table.allowsSelectionDuringEditing = NO;
    [table setEditing:YES animated:NO];
    self.view = table;
}
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return self.order.count;
}
- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    return @"拖动右侧手柄，从上往下查找。遇到「保留原名」就停止，灰色地区不会查询。修改后重新进入音乐页面即可使用新顺序。";
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [table dequeueReusableCellWithIdentifier:@"source"];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"source"];
    cell.accessibilityIdentifier = self.order[path.row];
    [self updateCell:cell inTable:table];
    cell.showsReorderControl = YES;
    return cell;
}
- (void)updateCell:(UITableViewCell *)cell inTable:(UITableView *)table {
    NSString *key = cell.accessibilityIdentifier;
    NSUInteger position = [self.order indexOfObject:key];
    if (position == NSNotFound) return;
    BOOL stop = [key isEqual:@"original"];
    BOOL active = position < [self.order indexOfObject:@"original"];
    cell.textLabel.text = self.regions[key];
    cell.textLabel.textColor = active ? UIColor.labelColor : stop ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
    UIImage *icon = [UIImage systemImageNamed:stop ? @"stop.circle" : (active ?
        [NSString stringWithFormat:@"%ld.circle.fill",(long)position+1] : @"minus.circle")];
    cell.imageView.image = icon;
    cell.imageView.tintColor = (active || stop) ? table.tintColor : UIColor.tertiaryLabelColor;
}
- (void)tableView:(UITableView *)table willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    [self updateCell:cell inTable:table];
}
- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path { return NO; }
- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}
- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    if (from.row == to.row) return;
    NSString *country = self.order[from.row];
    [self.order removeObjectAtIndex:from.row];
    [self.order insertObject:country atIndex:to.row];
    [self setPreferenceValue:self.order.copy specifier:self.specifier];
    // UIKit is still finishing its drag animation. A reload here leaves a
    // placeholder attached to the section header and displaces the first row.
    for (UITableViewCell *cell in table.visibleCells) [self updateCell:cell inTable:table];
}
@end
