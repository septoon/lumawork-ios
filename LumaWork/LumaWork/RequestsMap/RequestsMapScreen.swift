import SwiftUI

enum RequestsMapID {
    static let warehouse = "__warehouse__"
}

struct RequestsMapScreen<Card: View>: View {
    let requests: [MapRequest]
    let owner: String
    let warehouseAddress: String?
    @ViewBuilder let card: (Int) -> Card

    @StateObject private var controller = RequestMapController()
    @State private var resolved = ResolvedRequestPoints()
    private var points: [String: RequestPoint] { resolved.points }
    @State private var hiddenTypes: Set<String> = []
    @State private var showWarehouse = true
    @State private var selection: [String] = []
    @State private var missingOpen = false
    @State private var editing: MapRequest?
    @State private var revision = 0
    @Environment(\.scenePhase) private var scenePhase

    private var warehouse: MapRequest? {
        guard let address = warehouseAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty else { return nil }
        return MapRequest(id: RequestsMapID.warehouse, type: "Склад", address: address)
    }

    private var geocoder: RequestGeocoder { RequestGeocoder(owner: owner) }
    private var all: [MapRequest] { requests + [warehouse].compactMap { $0 } }

    var body: some View {
        let visible = requests.indices.filter { !hiddenTypes.contains(requests[$0].type) }
        let missing = visible.filter { points[requests[$0].id] == nil }
        let selectedIDs = Set(selection)
        let selected = visible.filter { selectedIDs.contains(requests[$0].id) && points[requests[$0].id] != nil }
        let depot = showWarehouse && warehouse != nil ? points[RequestsMapID.warehouse] : nil
        GeometryReader { proxy in
            ZStack {
                TimelineView(.periodic(from: .now, by: 60)) { time in
                    RequestMapView(controller: controller, pins: visible.compactMap { index in
                        let item = requests[index]
                        guard let point = points[item.id] else { return nil }
                        return RequestPin(id: item.id, point: point, type: item.type, urgent: item.urgent,
                                          overdue: item.deadline.map { $0 < time.date } ?? false)
                    }, warehouse: depot) { ids in
                        guard editing == nil else { return }
                        select(ids)
                    }
                }
                .ignoresSafeArea()
                if editing != nil {
                    Image(systemName: "plus.viewfinder").font(.largeTitle)
                        .foregroundStyle(.primary).padding(3).background(.thinMaterial, in: Circle()).allowsHitTesting(false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
                }
                VStack(spacing: 6) {
                    if controller.failed || controller.offline {
                        Button("Карта недоступна. Проверьте сеть и повторите") { controller.reload() }
                            .font(.footnote.bold()).padding(10).background(.regularMaterial, in: Capsule())
                    }
                    HStack(alignment: .top) {
                        if editing == nil && (!missing.isEmpty || (showWarehouse && warehouse != nil && depot == nil)) {
                            Button {
                                if missing.isEmpty, let warehouse {
                                    edit(warehouse)
                                } else {
                                    let open = !missingOpen
                                    select([])
                                    missingOpen = open
                                }
                            } label: {
                                Label(missing.isEmpty ? "Указать склад" : "Без координат · \(missing.count)", systemImage: "mappin.slash")
                                    .font(.subheadline.weight(.medium)).padding(12)
                            }
                            .background(.regularMaterial, in: Capsule())
                        }
                        Spacer()
                        VStack(spacing: 0) {
                            Button { controller.locate() } label: {
                                Label("Моё местоположение", systemImage: "location.fill").frame(width: 46, height: 46)
                            }
                            Button {
                                select([])
                                controller.fit()
                            } label: {
                                Label("Все заявки", systemImage: "arrow.up.left.and.arrow.down.right").frame(width: 46, height: 46)
                            }
                        }.labelStyle(.iconOnly).background(.regularMaterial, in: Capsule())
                    }.padding(.horizontal, 12)
                    Spacer(minLength: 0)
                    if let editing {
                        editor(editing)
                    } else if depot != nil, let warehouse, selection.contains(warehouse.id) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Склад").font(.headline)
                            Text(warehouse.address)
                            Button("Уточнить") { edit(warehouse) }.buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                        .padding(.horizontal, 12)
                        .simultaneousGesture(dismissCards)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if missingOpen ? !missing.isEmpty : !selected.isEmpty {
                        carousel(missingOpen ? missing : selected, width: proxy.size.width, height: proxy.size.height)
                            .simultaneousGesture(dismissCards)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Text("[OpenFreeMap](https://openfreemap.org/) © [OpenMapTiles](https://openmaptiles.org/) © [OpenStreetMap](https://www.openstreetmap.org/copyright) · [ODbL](https://opendatacommons.org/licenses/odbl/1-0/)")
                        .font(.caption2).minimumScaleFactor(0.75).lineLimit(1)
                        .padding(4).background(.regularMaterial, in: Capsule())
                }
                .padding(.vertical, 6)
            }
            .animation(.easeOut(duration: 0.22), value: selection)
            .animation(.easeOut(duration: 0.22), value: missingOpen)
        }
        .environment(\.allowsRequestAddressMaps, false)
        .navigationBarBackButtonHidden(false)
        .navigationTitle("Заявки на карте")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Заявки на карте").font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 14).padding(.vertical, 9).glassEffect()
            }
            ToolbarItem(placement: .topBarTrailing) { filters }
        }
        .task(id: Lookup(items: all, revision: revision)) { await resolve() }
        .onChange(of: scenePhase) { if scenePhase == .background { controller.cancelLocation() } }
        .onDisappear { controller.stop() }
        .alert("Карта", isPresented: Binding(get: { controller.locationError != nil },
                                            set: { if !$0 { controller.locationError = nil } })) {
            Button("Закрыть", role: .cancel) {}
        } message: { Text(controller.locationError ?? "") }
    }

    private struct Lookup: Equatable {
        let items: [MapRequest]
        let revision: Int
    }

    private func resolve() async {
        let input = all, resolver = geocoder
        let worker = Task.detached(priority: .userInitiated) { try resolver.resolve(input) }
        await withTaskCancellationHandler {
            if let result = try? await worker.value, !Task.isCancelled {
                resolved = result
                if let editing, !input.contains(editing) { self.editing = nil }
            }
        } onCancel: { worker.cancel() }
    }

    private var filters: some View {
        Menu {
            if !selection.isEmpty, !selection.contains(RequestsMapID.warehouse) {
                Button("Уточнить метку заявки") {
                    if let item = requests.first(where: { $0.id == controller.highlighted }) { edit(item) }
                }
            }
            if let warehouse {
                Toggle("Показывать склад", isOn: $showWarehouse)
                Button("Указать склад на карте") { edit(warehouse) }
            }
            Section("Типы заявок") {
                Button("Все типы") { hiddenTypes.removeAll() }
                ForEach(Set(requests.map(\.type)).sorted(), id: \.self) { type in
                    Toggle(type.isEmpty ? "Тип не указан" : type, isOn: Binding(
                        get: { !hiddenTypes.contains(type) },
                        set: { if $0 { hiddenTypes.remove(type) } else { hiddenTypes.insert(type) } }
                    ))
                }
            }
        } label: { Label("Фильтры", systemImage: "line.3.horizontal.decrease.circle") }
        .disabled(editing != nil)
        .onChange(of: hiddenTypes) { select([]) }
        .onChange(of: showWarehouse) { select([]) }
    }

    private func select(_ ids: [String]) {
        missingOpen = false
        selection = ids
        controller.highlight(ids.first)
    }

    private func edit(_ item: MapRequest) {
        select([])
        editing = item
        controller.edit(points[item.id])
    }

    private func editor(_ item: MapRequest) -> some View {
        VStack(spacing: 8) {
            Text(item.address.isEmpty ? item.id : item.address).font(.subheadline.bold()).lineLimit(3)
            Text("Приблизьте карту и наведите прицел на здание").font(.caption)
            HStack {
                Button("Отмена") { editing = nil }
                if resolved.manual.contains(item.id) {
                    Button("Снять", role: .destructive) {
                        geocoder.save(nil, for: item)
                        editing = nil
                        revision += 1
                    }
                }
                Spacer()
                Button("Сохранить") {
                    guard let point = controller.confirmedCenter else {
                        controller.locationError = "Приблизьте карту до уровня здания."
                        return
                    }
                    geocoder.save(point, for: item)
                    if item.id == RequestsMapID.warehouse { showWarehouse = true }
                    editing = nil
                    revision += 1
                }.buttonStyle(.borderedProminent)
            }
        }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 10)
    }

    private var dismissCards: some Gesture {
        DragGesture(minimumDistance: 20).onEnded { drag in
            if drag.translation.height > 65 && drag.translation.height > abs(drag.translation.width) * 1.4 { select([]) }
        }
    }

    private func carousel(_ indices: [Int], width: CGFloat, height: CGFloat) -> some View {
        let items = indices.map { requests[$0] }
        return RequestCarousel(items: items, width: width, height: height, highlight: { id in
            if !missingOpen { controller.highlight(id) }
        }) { index in
            let item = items[index]
            card(indices[index])
            if missingOpen {
                Button("Указать на карте") { edit(item) }.buttonStyle(.glass)
            }
        }.id(selection)
    }
}

// Paging only changes the highlight layer, never the GeoJSON source or the list index.
private struct RequestCarousel<Content: View>: View {
    let items: [MapRequest]
    let width: CGFloat
    let height: CGFloat
    let highlight: (String?) -> Void
    @ViewBuilder let content: (Int) -> Content
    @State private var current: String?
    @State private var heights: [String: CGFloat] = [:]

    var body: some View {
        let measuredHeight = (current ?? items.first?.id).flatMap { heights[$0] } ?? 400
        let itemWidth = min(480, width - (items.count == 1 ? 24 : 56))
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    ScrollView {
                        VStack(spacing: 6) { content(index) }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { size in
                                if size > 0 { heights[item.id] = size }
                            }
                    }
                    .defaultScrollAnchor(.bottom, for: .alignment)
                    .scrollBounceBehavior(.always, axes: .vertical)
                    .frame(width: itemWidth)
                    .id(item.id)
                }
            }.scrollTargetLayout()
        }
        .safeAreaPadding(.leading, 12)
        .safeAreaPadding(.trailing, max(12, width - itemWidth - 12))
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        .scrollPosition(id: $current, anchor: .leading)
        .frame(height: min(measuredHeight, height * 0.55))
        .animation(.easeOut(duration: 0.18), value: measuredHeight)
        .onChange(of: current, initial: true) { _, id in highlight(id ?? items.first?.id) }
    }
}
