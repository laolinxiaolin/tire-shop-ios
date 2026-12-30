import SwiftUI

struct CustomerWarehousePrice: Decodable, Equatable {
    let warehouseId: String
    let priceLevel: PriceLevel?
}

struct WarehousePriceWrite: Encodable {
    let priceLevel: PriceLevel?

    private enum CodingKeys: CodingKey { case priceLevel }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(priceLevel, forKey: .priceLevel)
    }
}

extension CustomersAPI {
    func availableSalespeople(legacy: Bool) async throws -> [CustomerSalesperson] {
        if legacy {
            let page = try await EmployeesAPI().list(status: "ACTIVE", pageSize: 1000)
            return page.items.map { CustomerSalesperson(id: $0.id, fullName: $0.fullName, status: $0.status) }
        }
        return try await client.request("/customers/salespeople")
    }

    func prices(customerID: String) async throws -> [CustomerWarehousePrice] {
        try await client.request("/customers", pathSegments: [customerID, "warehouses"], cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func setPrice(customerID: String, warehouseID: String, price: PriceLevel?) async throws -> CustomerWarehousePrice {
        try await client.request("/customers", pathSegments: [customerID, "warehouses", warehouseID], method: "PUT",
                                 body: WarehousePriceWrite(priceLevel: price))
    }
}

struct CustomerWarehousePricing: View {
    let customer: Customer
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var i18n: I18nStore
    @State private var sites: [Warehouse]?
    @State private var levels: [String: PriceLevel] = [:]
    @State private var draft: [String: PriceLevel] = [:]
    @State private var saving: String?
    @State private var problem: String?
    @State private var reload = 0

    private var defaultPrice: String {
        let label = i18n.t(customer.priceLevel?.localizationKey ?? "customers.level.unassigned")
        return i18n.shop("Default", "默认") + " · " + label
    }

    var body: some View {
        Form {
            if let problem {
                InlineErrorText(message: problem)
                if sites == nil { Button(i18n.t("common.retry")) { reload += 1 } }
            }
            if let sites {
                if sites.isEmpty {
                    Text(i18n.shop("No additional warehouses", "暂无其他仓库"))
                }
                ForEach(sites) { site in
                    Section {
                        Picker(i18n.t("customers.priceLevel"), selection: $draft[site.id]) {
                            Text(defaultPrice).tag(Optional<PriceLevel>.none)
                            ForEach(PriceLevel.allCases) { level in
                                Text(i18n.t(level.localizationKey)).tag(Optional(level))
                            }
                        }
                        if !site.active {
                            Text(i18n.t("warehouses.inactive")).foregroundStyle(.secondary)
                        } else if saving == site.id {
                            ProgressView()
                        } else if levels[site.id] != draft[site.id] {
                            Button(i18n.t("common.save")) { Task { await save(site) } }
                        }
                    } header: {
                        Text(site.code + " · " + site.name)
                    }
                    .disabled(!site.active || saving != nil)
                }
            } else if problem == nil { ProgressView() }
        }
        .navigationTitle(i18n.shop("Warehouse pricing", "仓库定价"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reload) {
            guard auth.user?.isAdmin == true else { return }
            let session = AppSessionIdentity(auth)
            problem = nil
            do {
                async let directory = WarehousesAPI().list()
                async let prices = CustomersAPI().prices(customerID: customer.id)
                let (locations, rows) = try await (directory, prices)
                guard session.isCurrent(auth), !Task.isCancelled else { return }
                var current = [String: PriceLevel]()
                for row in rows { current[row.warehouseId] = row.priceLevel }
                levels = current
                draft = current
                sites = locations.filter { $0.code != "MAIN" && ($0.active || current[$0.id] != nil) }
            } catch { if session.isCurrent(auth), !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func save(_ site: Warehouse) async {
        guard auth.user?.isAdmin == true, site.active, site.code != "MAIN", saving == nil else { return }
        let session = AppSessionIdentity(auth)
        saving = site.id
        problem = nil
        defer { saving = nil }
        do {
            let row = try await CustomersAPI().setPrice(customerID: customer.id, warehouseID: site.id, price: draft[site.id])
            guard session.isCurrent(auth) else { return }
            guard row.warehouseId == site.id else { throw URLError(.badServerResponse) }
            levels[site.id] = row.priceLevel
            draft[site.id] = row.priceLevel
            BrowsingRecords.changed(.customer, id: customer.id)
        } catch { if session.isCurrent(auth) { problem = error.localizedDescription } }
    }
}
