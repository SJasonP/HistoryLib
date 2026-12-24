import SwiftUI

struct LibrarySearchField: View {
    @Binding var text: String
    let focusRequestToken: Int
    var onSubmit: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("Search keywords", text: $text)
                .textFieldStyle(.plain)
                .focusEffectDisabled()
                .submitLabel(.search)
#if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
#endif
                .focused($isFocused)
                .onSubmit {
                    onSubmit()
                }
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .clearableTextInput($text)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .searchFieldSurface()
        .overlay(
            Capsule()
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08),
                    lineWidth: isFocused ? 1.5 : 0.75
                )
                .allowsHitTesting(false)
        )
        .contentShape(Capsule())
        .onTapGesture {
            if !isFocused {
                isFocused = true
            }
        }
        .onChange(of: focusRequestToken) { _, _ in
            isFocused = true
        }
    }
}
