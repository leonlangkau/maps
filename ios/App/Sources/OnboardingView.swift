import SwiftUI

/// The first launch: what the app does, and why it wants location.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(LinearGradient(
                                    colors: [RadarGlass.route, Color(red: 0.16, green: 0.35, blue: 0.85)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ))
                        )
                    Text("Radar AU")
                        .font(.largeTitle.weight(.bold))
                    Text("Cameras, police and hazards called out before you reach them, directions that know about them, and the cheapest fuel on your way.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 32)

                VStack(alignment: .leading, spacing: 22) {
                    FeatureRow(
                        systemImage: "camera.fill",
                        tint: RadarGlass.warning,
                        title: "Warnings that know your road",
                        text: "Fixed and mobile cameras from government data, with police and hazards reported by drivers. Something on your road is called out earlier than something just nearby."
                    )
                    FeatureRow(
                        systemImage: "arrow.triangle.turn.up.right.diamond.fill",
                        tint: RadarGlass.route,
                        title: "Turn-by-turn with live traffic",
                        text: "Spoken directions on Apple Maps, and routes compared by how many cameras they pass, not only by time."
                    )
                    FeatureRow(
                        systemImage: "fuelpump.fill",
                        tint: RadarGlass.affirm,
                        title: "Cheapest fuel on the way",
                        text: "Prices from the state fuel schemes, ranked by what the stop really costs, detour included. 98 is the default."
                    )
                    FeatureRow(
                        systemImage: "rectangle.on.rectangle",
                        tint: RadarGlass.caution,
                        title: "Runs under Waze",
                        text: "Drive with Waze or Google Maps if you like. Warnings keep coming from the background."
                    )
                }

                Label {
                    Text("Radar AU uses your location while you drive, including in the background. It stays on the phone, except the area around you when hazards and fuel prices are fetched and the spot of anything you report.")
                } icon: {
                    Image(systemName: "location.fill")
                        .foregroundStyle(RadarGlass.route)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                model.finishOnboarding()
            } label: {
                Text("Continue")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: 560)
            .background(.bar)
        }
    }
}

private struct FeatureRow: View {
    let systemImage: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
