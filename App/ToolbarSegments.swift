import SwiftUI

/// The toolbar's segmented picker: a glass capsule as tall as the toolbar circles, with the chosen option in a lighter
/// capsule. Every option gets the same padding around its title, so short and long titles get the same room.
/// Its toolbar item hides the shared glass, which would wrap this capsule in a second one.
struct ToolbarSegments<Value: Hashable>: View {
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    @Namespace private var selectionSpace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let isSelected = option.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.body)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .padding(.horizontal, Theme.Space.m)
                        .frame(maxHeight: .infinity)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Theme.selectedFill)
                                    .matchedGeometryEffect(id: "selection", in: selectionSpace)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(Theme.Space.xs)
        .frame(height: Theme.toolbarCircle)
        .glassEffect(.regular, in: .capsule)
        .fixedSize()
    }
}
