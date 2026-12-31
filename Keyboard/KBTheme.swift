import UIKit

extension UIColor {

    /// 按键底色（键盘背景用透明，透出系统自带的圆角材质，避免和系统容器“脱节”）
    static let kbKey = UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(red: 0.27, green: 0.27, blue: 0.29, alpha: 1)
        }
        return UIColor.white
    }

    /// 按键文字颜色
    static let kbKeyText = UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor.white
        }
        return UIColor.black
    }
}
