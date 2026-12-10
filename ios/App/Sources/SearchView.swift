import CoreLocation
import RadarKit
import SwiftUI

private struct Category: Identifiable {
    let id: String
    let title: String
    let query: String
    let symbol: String
    let color: Color
}

private let categories = [
    Category(id: "coffee", title: "Coffee", query: "coffee", symbol: "cup.and.saucer.fill", color: .brown),
    Category(id: "food", title: "Food", query: "restaurant", symbol: "fork.knife", color: .orange),
    Category(id: "parking", title: "Parking", query: "parking", symbol: "parkingsign", color: .blue),
    Category(id: "toilets", title: "Toilets", query: "public toilets", symbol: "toilet.fill", color: .teal),
    Category(id: "ev", title: "EV charging", query: "EV charging", symbol: "bolt.fill", color: .green),
]

/// Where to? Addresses and places from Apple, plus saved and recent places.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var presented = true

    var body: some View {
        let search = model.search
        let text = Binding(
            get: { model.search.query },
            set: { model.search.update(query: $0) }
        )

        NavigationStack {
            List {
                if search.query.isEmpty, search.categoryTitle == nil {
                    Section {
                        chips
                            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                    if !model.places.saved.isEmpty {
                        Section("Saved") {
                            ForEach(model.places.saved) { place in
                                PlaceRow(place: place, symbol: "star.fill", tint: RadarGlass.caution, from: model.fix) {
                                    model.preview(place)
                                }
                                .swipeActions {
                                    Button(role: .destructive) {
                                        model.toggleSaved(place)
                                    } label: {
                                        Label("Remove", systemImage: "star.slash")
                                    }
                                }
                            }
                        }
                    }
                    if !model.places.recents.isEmpty {
                        Section("Recent") {
                            ForEach(model.places.recents) { place in
                                PlaceRow(place: place, symbol: "clock.fill", tint: .gray, from: model.fix) {
                                    model.preview(place)
                                }
                                .swipeActions {
                                    Button(role: .destructive) {
                                        model.removeRecent(place)
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    if model.places.saved.isEmpty, model.places.recents.isEmpty {
                        Section {
                            Text("Search for an address or a place. You can also hold your finger on the map to drop a pin.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let title = search.categoryTitle {
                    Section(title) {
                        if search.categoryResults.isEmpty, !search.isBusy {
                            Text(search.failed ? "Search is unavailable. Check your signal." : "Nothing nearby.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(search.categoryResults) { place in
                            PlaceRow(place: place, symbol: "mappin", tint: .red, from: model.fix) {
                                model.preview(place)
                            }
                        }
                    }
                } else {
                    Section {
                        if search.suggestions.isEmpty, !search.isBusy {
                            Text(search.failed ? "Search is unavailable. Check your signal." : "No matches yet.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(search.suggestions) { suggestion in
                            Button {
                                Task { await model.choose(suggestion) }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(.red)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(suggestion.title)
                                            .foregroundStyle(.primary)
                                        if !suggestion.subtitle.isEmpty {
                                            Text(suggestion.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay(alignment: .top) {
                if search.isBusy {
                    ProgressView()
                        .padding(.top, 12)
                }
            }
            .searchable(
                text: text,
                isPresented: $presented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search places or addresses"
            )
            .autocorrectionDisabled()
            .navigationTitle("Where to?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                CategoryChip(title: "Cheapest fuel", symbol: "fuelpump.fill", color: RadarGlass.affirm) {
                    model.openFuel()
                }
                ForEach(categories) { category in
                    CategoryChip(title: category.title, symbol: category.symbol, color: category.color) {
                        Task { await model.search.searchCategory(category.title, query: category.query) }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

private struct CategoryChip: View {
    let title: String
    let symbol: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(color)
                .background(Capsule().fill(color.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }
}

struct PlaceRow: View {
    let place: Place
    let symbol: String
    let tint: Color
    let from: Fix?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(tint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = place.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let from {
                    Text(TripFormat.tripDistance(Geo.distanceM(from.lat, from.lon, place.lat, place.lon)))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
