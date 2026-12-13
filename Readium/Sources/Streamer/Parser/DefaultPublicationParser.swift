//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import ReadiumShared

/// Default implementation of ``PublicationParser``. Shpindle only hands EPUBs to Readium
/// (PDFs open in PDFKit), so this is the EPUB parser alone.
public final class DefaultPublicationParser: CompositePublicationParser {
    public init(additionalParsers: [PublicationParser] = []) {
        super.init(additionalParsers + [EPUBParser()])
    }
}
