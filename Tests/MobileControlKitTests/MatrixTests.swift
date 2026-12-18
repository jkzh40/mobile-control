import Foundation
import XCTest

@testable import MobileControlKit

final class MatrixTests: XCTestCase {
    /// Fails if the sweep skips or repeats a combination, or names its
    /// directories in another order than the matrix's axes.
    func testEveryCombinationPlaysOnceNamedByItsValues() throws {
        let matrix = try JSONDecoder().decode(
            Matrix.self,
            from: Data(
                #"{"appearance": ["light", "dark"], "locale": ["de_DE", "ar"], "pseudo": ["none", "rightToLeft"]}"#.utf8
            ))
        XCTAssertEqual(
            matrix.combinations.map(\.name),
            [
                "de_DE-none-light", "de_DE-none-dark", "de_DE-rightToLeft-light", "de_DE-rightToLeft-dark",
                "ar-none-light", "ar-none-dark", "ar-rightToLeft-light", "ar-rightToLeft-dark",
            ])
    }

    /// Fails if a combination stops giving the app Apple's launch arguments
    /// for its language, region, pseudolanguage or text size.
    func testACombinationsLaunchArgumentsSetTheAppsLanguageAndTextSize() {
        var combination = MatrixCombination()
        combination.locale = "de_DE"
        combination.pseudo = .doubleLength
        combination.contentSize = .accessibilityExtraExtraExtraLarge
        XCTAssertEqual(
            combination.launchArguments,
            [
                "-AppleLanguages", "(de)", "-AppleLocale", "de_DE", "-NSDoubleLocalizedStrings", "YES",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ])
        combination = MatrixCombination()
        combination.pseudo = .rightToLeft
        XCTAssertEqual(
            combination.launchArguments,
            ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
    }

    func testAMatrixWithoutValuesOrWithAnUnknownAxisIsRejected() {
        for json in [
            "{}", #"{"locale": []}"#, #"{"locale": ["de", "de"]}"#, #"{"language": ["de"]}"#,
            #"{"locale": ["de DE"]}"#, #"{"pseudo": ["accented"]}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(Matrix.self, from: Data(json.utf8)), json)
        }
    }
}
