import UIKit

extension UIColor {

    /// 键盘底色
    static let kbBackground = UIColor { trait in
        if trait.userInterfaceStyle == .dark {
            return UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        }
        return UIColor(red: 0.82, green: 0.84, blue: 0.87, alpha: 1)
    }

    /// 按键底色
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
