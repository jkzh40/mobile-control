import Foundation
import XCUIAutomation

enum MobileControlTestError: LocalizedError {
    case missingPlan
    case invalidBase64
    case unsupportedVersion(Int)
    case invalidCommand(String)
    case missingSelector(String)
    case elementNotFound(String)
    case invalidElementType(String)

    var errorDescription: String? {
        switch self {
        case .missingPlan:
            return "MOBILE_CONTROL_PLAN_BASE64 was not supplied to the test runner"
        case .invalidBase64:
            return "MOBILE_CONTROL_PLAN_BASE64 is not valid base64-encoded JSON"
        case .unsupportedVersion(let version):
            return "unsupported plan version: \(version)"
        case .invalidCommand(let message):
            return message
        case .missingSelector(let action):
            return "\(action) requires a selector"
        case .elementNotFound(let description):
            return "element did not appear: \(description)"
        case .invalidElementType(let type):
            return "unsupported element type: \(type)"
        }
    }
}

extension XCUIElement.ElementType {
    static func named(_ input: String?) throws -> XCUIElement.ElementType {
        let name = (input ?? "any")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased()

        let types: [String: XCUIElement.ElementType] = [
            "any": .any,
            "other": .other,
            "application": .application,
            "group": .group,
            "window": .window,
            "sheet": .sheet,
            "alert": .alert,
            "dialog": .dialog,
            "button": .button,
            "radiobutton": .radioButton,
            "radiogroup": .radioGroup,
            "checkbox": .checkBox,
            "popover": .popover,
            "keyboard": .keyboard,
            "key": .key,
            "navigationbar": .navigationBar,
            "tabbar": .tabBar,
            "toolbar": .toolbar,
            "statusbar": .statusBar,
            "table": .table,
            "tablerow": .tableRow,
            "collectionview": .collectionView,
            "slider": .slider,
            "pageindicator": .pageIndicator,
            "progressindicator": .progressIndicator,
            "activityindicator": .activityIndicator,
            "segmentedcontrol": .segmentedControl,
            "picker": .picker,
            "pickerwheel": .pickerWheel,
            "switch": .switch,
            "toggle": .toggle,
            "link": .link,
            "image": .image,
            "icon": .icon,
            "searchfield": .searchField,
            "scrollview": .scrollView,
            "statictext": .staticText,
            "text": .staticText,
            "textfield": .textField,
            "securetextfield": .secureTextField,
            "datepicker": .datePicker,
            "textview": .textView,
            "menu": .menu,
            "menuitem": .menuItem,
            "map": .map,
            "webview": .webView,
            "cell": .cell,
            "stepper": .stepper,
            "tab": .tab,
        ]

        guard let type = types[name] else {
            throw MobileControlTestError.invalidElementType(input ?? "")
        }
        return type
    }

    var displayName: String {
        switch self {
        case .any: "any"
        case .other: "other"
        case .application: "application"
        case .group: "group"
        case .window: "window"
        case .sheet: "sheet"
        case .alert: "alert"
        case .dialog: "dialog"
        case .button: "button"
        case .radioButton: "radioButton"
        case .radioGroup: "radioGroup"
        case .checkBox: "checkBox"
        case .popover: "popover"
        case .keyboard: "keyboard"
        case .key: "key"
        case .navigationBar: "navigationBar"
        case .tabBar: "tabBar"
        case .toolbar: "toolbar"
        case .statusBar: "statusBar"
        case .table: "table"
        case .tableRow: "tableRow"
        case .collectionView: "collectionView"
        case .slider: "slider"
        case .pageIndicator: "pageIndicator"
        case .progressIndicator: "progressIndicator"
        case .activityIndicator: "activityIndicator"
        case .segmentedControl: "segmentedControl"
        case .picker: "picker"
        case .pickerWheel: "pickerWheel"
        case .switch: "switch"
        case .toggle: "toggle"
        case .link: "link"
        case .image: "image"
        case .icon: "icon"
        case .searchField: "searchField"
        case .scrollView: "scrollView"
        case .staticText: "staticText"
        case .textField: "textField"
        case .secureTextField: "secureTextField"
        case .datePicker: "datePicker"
        case .textView: "textView"
        case .menu: "menu"
        case .menuItem: "menuItem"
        case .map: "map"
        case .webView: "webView"
        case .cell: "cell"
        case .stepper: "stepper"
        case .tab: "tab"
        default: "type-\(rawValue)"
        }
    }
}
