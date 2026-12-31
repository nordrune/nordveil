// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(UniformTypeIdentifiers)
    import UniformTypeIdentifiers

    extension PasteType {
        /// With what the system knows about it. For the app and its share extension.
        public static func known(_ identifier: String) -> PasteType {
            let type = UTType(identifier)
            let preferred = type?.preferredFilenameExtension.map { [$0] } ?? []
            return PasteType(
                identifier, supertypes: Set((type?.supertypes ?? []).map(\.identifier)),
                extensions: preferred + (type?.tags[.filenameExtension] ?? []))
        }
    }
#endif
