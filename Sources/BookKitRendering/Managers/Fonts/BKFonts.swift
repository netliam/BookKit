//
//  BKFonts.swift
//  BookKit
//
//  Created by Josep Cerdá Penadés on 29/10/25.
//

import CoreText
import SwiftUI

enum BKFonts {

    case andadaPro(CGFloat)
    case lato(CGFloat)
    case raleway(CGFloat)
    case roboto(CGFloat)
    case lora(CGFloat)

    var uiFont: BKFont {
        switch self {
        case .andadaPro(let size):
            return BKFont.init(name: "AndadaPro-Regular", size: size) ?? BKFont.systemFont(ofSize: size)
        case .lato(let size):
            return BKFont.init(name: "Lato-Regular", size: size) ?? BKFont.systemFont(ofSize: size)
        case .raleway(let size):
            return BKFont.init(name: "Raleway-Regular", size: size) ?? BKFont.systemFont(ofSize: size)
        case .roboto(let size):
            return BKFont.init(name: "Roboto-Regular", size: size) ?? BKFont.systemFont(ofSize: size)
        case .lora(let size):
            return BKFont.init(name: "Lora-Regular", size: size) ?? BKFont.systemFont(ofSize: size)
        }
    }

    static func registerAllFontsIfNeeded() {
        _ = registrationToken
    }

    private static let registrationToken: Void = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        let fontURLs = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        for url in fontURLs {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()
}

// MARK: - SwiftUI Font

extension Font {
   static func fontType(_ style: BKFonts) -> Font {
       Font(style.uiFont)
   }
}
