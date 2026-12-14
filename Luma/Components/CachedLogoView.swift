import SwiftUI
import UIKit

/// Renders a cached merchant/bank logo inside a circular tile with smart plate framing
/// (`white`, `black`, or `cover`), falling back cleanly when no logo is cached.
struct CachedLogoTile<Fallback: View>: View {
    let slug: String?
    let plate: LogoPlate
    var size: CGFloat = 40
    var elevatedShadow: Bool = false
    @ViewBuilder let fallback: () -> Fallback

    @State private var loadedImage: UIImage?
    @State private var resolvedPlate: LogoPlate

    init(
        slug: String?,
        plate: LogoPlate = .white,
        size: CGFloat = 40,
        elevatedShadow: Bool = false,
        @ViewBuilder fallback: @escaping () -> Fallback
    ) {
        self.slug = slug
        self.plate = plate
        self.size = size
        self.elevatedShadow = elevatedShadow
        self.fallback = fallback
        self._resolvedPlate = State(initialValue: plate)
    }

    var body: some View {
        Group {
            if let image = loadedImage {
                logoCircle(image: image, plate: resolvedPlate)
            } else {
                fallback()
            }
        }
        .frame(width: size, height: size)
        .task(id: slug) {
            guard let slug, !slug.isEmpty else {
                loadedImage = nil
                return
            }
            if case .hit(let cached) = await LogoCache.shared.lookup(slug: slug),
               let img = UIImage(data: cached.pngData) {
                loadedImage = img
                resolvedPlate = cached.plate
            } else {
                loadedImage = nil
            }
        }
    }

    @ViewBuilder
    private func logoCircle(image: UIImage, plate: LogoPlate) -> some View {
        ZStack {
            switch plate {
            case .cover:
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            case .white:
                Circle()
                    .fill(Color.white)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.60, height: size * 0.60)
            case .black:
                Circle()
                    .fill(Color.black)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.60, height: size * 0.60)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(LumaColor.hairline, lineWidth: 0.5)
        )
        .shadow(
            color: elevatedShadow ? LumaColor.floatShadow : .clear,
            radius: elevatedShadow ? 12 : 0,
            y: elevatedShadow ? 4 : 0
        )
    }
}

/// Directional arrow circular tile used when a transaction has no recognized brand logo.
struct TransactionDirectionTile: View {
    let kind: TransactionKind
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle()
                .fill(backgroundColor)
            Image(systemName: symbolName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(foregroundColor)
        }
        .frame(width: size, height: size)
    }

    private var backgroundColor: Color {
        switch kind {
        case .income: LumaColor.incomeSoft
        case .expense, .transfer: LumaColor.surface2
        }
    }

    private var foregroundColor: Color {
        switch kind {
        case .income: LumaColor.income
        case .expense, .transfer: LumaColor.ink
        }
    }

    private var symbolName: String {
        switch kind {
        case .income: "arrow.down.left"
        case .expense: "arrow.up.right"
        case .transfer: "arrow.left.arrow.right"
        }
    }
}

/// Account type icon circular tile used when an account has no bank/wallet logo.
struct AccountKindTile: View {
    let kind: AccountKind
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Circle()
                .fill(LumaColor.surface2)
            Image(systemName: kind.systemSymbol)
                .font(.system(size: size * 0.45, weight: .medium))
                .foregroundStyle(LumaColor.ink)
        }
        .frame(width: size, height: size)
    }
}
