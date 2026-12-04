import SwiftUI

struct SearchablePicker: View {
    struct Option: Identifiable {
        let id: String
        let title: String
        let searchText: String

        init(id: String, title: String, keywords: [String] = []) {
            self.id = id
            self.title = title
            self.searchText = ([title, id] + keywords).joined(separator: " ")
        }
    }

    struct Group: Identifiable {
        var title = ""
        let options: [Option]

        var id: String { title }
    }

    let title: String
    @Binding var selection: String
    let groups: [Group]

    @State private var isPresented = false
    @State private var query = ""
    @State private var highlightedID: String?
    @FocusState private var searchFocused: Bool

    init(_ title: String, selection: Binding<String>, options: [Option]) {
        self.init(title, selection: selection, groups: [Group(options: options)])
    }

    init(_ title: String, selection: Binding<String>, groups: [Group]) {
        self.title = title
        self._selection = selection
        self.groups = groups
    }

    private var selectedTitle: String {
        for group in groups {
            if let option = group.options.first(where: { $0.id == selection }) {
                return option.title
            }
        }
        return selection.isEmpty ? "Choose \(title.lowercased())" : selection
    }

    private var searchTerms: [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func matchingGroups(for terms: [String]) -> [Group] {
        guard !terms.isEmpty else { return groups.filter { !$0.options.isEmpty } }

        return groups.compactMap { group in
            let matches = group.options.filter { option in
                terms.allSatisfy { term in
                    option.searchText.range(
                        of: term, options: [.caseInsensitive, .diacriticInsensitive], locale: .current
                    ) != nil
                }
            }
            return matches.isEmpty ? nil : Group(title: group.title, options: matches)
        }
    }

    var body: some View {
        Button {
            query = ""
            highlightedID = nil
            isPresented = true
        } label: {
            HStack(spacing: 8) {
                Text(selectedTitle)
                    .lineLimit(1)
                    .frame(maxWidth: 200, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
        .accessibilityValue(selectedTitle)
        .help(selectedTitle)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            searchPopover
        }
    }

    private var searchPopover: some View {
        let terms = searchTerms
        let matches = matchingGroups(for: terms)

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search by name or ID", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search \(title.lowercased()) options")
                    .focused($searchFocused)
                    .onKeyPress(.upArrow) { moveHighlight(by: -1, in: matches) }
                    .onKeyPress(.downArrow) { moveHighlight(by: 1, in: matches) }
                    .onSubmit {
                        let options = matches.flatMap(\.options)
                        let targetID = highlightedID ?? (terms.isEmpty ? selection : options.first?.id)
                        if let option = options.first(where: { $0.id == targetID }) {
                            choose(option)
                        }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(8)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

            if matches.isEmpty {
                Text(terms.isEmpty ? "No options available" : "No matching results")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                resultsList(matches)
            }
        }
        .padding(12)
        .frame(width: 360, height: 330)
        .defaultFocus($searchFocused, true)
        .onChange(of: query) {
            highlightedID = nil
        }
        .onExitCommand {
            isPresented = false
        }
    }

    private func resultsList(_ matches: [Group]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Color.clear.frame(height: 0).id(ScrollTarget.top)
                    ForEach(matches) { group in
                        if !group.title.isEmpty {
                            Text(group.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 8)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.options) { option in
                            resultRow(option)
                                .id(option.id)
                        }
                    }
                }
            }
            .onChange(of: query) {
                scroll.scrollTo(ScrollTarget.top, anchor: .top)
            }
            .onChange(of: highlightedID) { _, id in
                if let id { scroll.scrollTo(id) }
            }
        }
    }

    private enum ScrollTarget {
        case top
    }

    private func resultRow(_ option: Option) -> some View {
        let isSelected = option.id == selection

        return Button {
            choose(option)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title).lineLimit(1)
                    if option.title.caseInsensitiveCompare(option.id) != .orderedSame {
                        Text(option.id)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(studioMint)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(highlightedID == option.id ? studioMint.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func choose(_ option: Option) {
        selection = option.id
        isPresented = false
    }

    private func moveHighlight(by offset: Int, in matches: [Group]) -> KeyPress.Result {
        let options = matches.flatMap(\.options)
        guard !options.isEmpty else { return .ignored }
        let currentIndex = options.firstIndex { $0.id == highlightedID }
        let nextIndex = currentIndex.map { $0 + offset } ?? (offset > 0 ? 0 : options.count - 1)
        highlightedID = options[min(max(nextIndex, 0), options.count - 1)].id
        return .handled
    }
}
