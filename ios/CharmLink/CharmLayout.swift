import SwiftUI

enum CharmPalette {
    static let background = Color(red: 0.035, green: 0.06, blue: 0.085)
    static let card = Color(red: 0.075, green: 0.106, blue: 0.14)
    static let accent = Color(red: 0.64, green: 0.86, blue: 1)
}

struct CharmPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(CharmPalette.background.ignoresSafeArea())
    }
}

struct CharmCard<Content: View>: View {
    var title: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(CharmPalette.card, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(.white.opacity(0.08))
                .allowsHitTesting(false)
        }
    }
}
