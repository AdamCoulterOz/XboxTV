import SwiftUI

struct SearchView: View {
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Color.clear
                .searchable(text: $query, placement: .automatic, prompt: "Search")
        }
    }
}
