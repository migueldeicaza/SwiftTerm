import XCTest
@testable import SwiftTerm

final class HangulControlTests: XCTestCase {
    func testEveryTwoSetKeyIncludingShiftedJamo() {
        let jamo = Array("ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡㅃㅉㄸㄲㅆㅒㅖ")
        let keys = Array("qwertyuiopasdfghjklzxcvbnmQWERTOP")
        XCTAssertEqual(jamo.count, keys.count)
        for (jamo, key) in zip(jamo, keys) {
            XCTAssertEqual(HangulInput.qwertyKey(for: String(jamo)), String(key))
        }
    }

    func testNonKeyTextIsNotMapped() {
        for text in ["", "한", "한글", "ㄳ", "ㅘ", "jj", "🙂", "é", "1", "J"] {
            XCTAssertNil(HangulInput.qwertyKey(for: text), text)
        }
    }
}
