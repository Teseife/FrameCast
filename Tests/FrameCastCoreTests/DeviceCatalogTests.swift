import XCTest
@testable import FrameCastCore

final class DeviceCatalogTests: XCTestCase {
    private let bundled = DeviceCatalog.bundled

    private func catalog(_ json: String) throws -> DeviceCatalog {
        try DeviceCatalog.decode(Data(json.utf8))
    }

    private let phoneJSON = """
    {"id": "custom-my-pro", "name": "My Pro", "family": "iPhone", "pixelWidth": 2622, "pixelHeight": 1206,
     "scale": 3, "ppi": 460, "cornerRadius": 62, "border": 14.8, "band": 7.9,
     "cutout": {"shape": "island", "width": 100, "height": 35, "top": 14, "cornerRadius": 12},
     "buttons": {"layout": "phone", "actionButton": true, "cameraControl": true},
     "finishes": ["orange", "custom-sunset"], "basedOn": "iphone-17-pro"}
    """

    func testBundledCatalogIsConsistent() throws {
        XCTAssertGreaterThanOrEqual(bundled.models.count, 28)
        XCTAssertEqual(Set(bundled.models.map(\.id)).count, bundled.models.count, "model IDs are unique")
        XCTAssertEqual(Set(bundled.finishes.map(\.id)).count, bundled.finishes.count, "finish IDs are unique")
        let finishIDs = Set(bundled.finishes.map(\.id))
        for model in bundled.models {
            XCTAssertEqual(model.problems, [], model.id)
            XCTAssertFalse(model.finishes.isEmpty, model.id)
            XCTAssertTrue(Set(model.finishes).isSubset(of: finishIDs), model.id)
        }
        XCTAssertTrue(Set(bundled.defaultFinishes).isSubset(of: finishIDs))
        XCTAssertNotNil(bundled.finish(id: DeviceCatalog.defaultFinishID))
    }

    /// Only models the current iOS and iPadOS still run on: iPhone 11 and later, iPhone SE 2nd and
    /// 3rd gen, iPad 9th gen and later. The iPhone 8 Plus screen belongs to no supported iPhone.
    func testBundledCatalogOffersOnlySupportedModels() {
        XCTAssertNil(bundled.model(id: "iphone-8-plus"))
        // An 8 Plus screen is the SE's shape, so it still gets the classic frame.
        XCTAssertEqual(bundled.match(width: 1242, height: 2208, kind: .iPhone)?.id, "iphone-se")
        let names = bundled.models.map(\.name).joined(separator: " ")
        for retired in ["iPhone 8", "XS", "XR", "iPhone X "] {
            XCTAssertFalse(names.contains(retired), retired)
        }
    }

    func testBundledCatalogKeepsEarlierMeasurements() throws {
        let pro = try XCTUnwrap(bundled.model(id: "iphone-17-pro-max"))
        XCTAssertEqual(pro.pixelWidth, 1320)
        XCTAssertEqual(pro.border, 14.2)
        XCTAssertEqual(pro.cutout, DeviceProfile.Cutout(shape: .island, width: 125, height: 37, top: 14))
        XCTAssertEqual(pro.buttons, .phone(actionButton: true, cameraControl: false), "Camera Control is not drawn on built-in models")
        let mini = try XCTUnwrap(bundled.model(id: "iphone-12-mini"))
        XCTAssertEqual(mini.cutout, DeviceProfile.Cutout(shape: .notch, width: 209, height: 30))
        let se = try XCTUnwrap(bundled.model(id: "iphone-se"))
        XCTAssertNil(se.cutout)
        XCTAssertEqual(se.chin, 81.5)
        XCTAssertEqual(se.buttons, .classicPhone)
    }

    func testIPhone18ProsHaveTheSmallerIslandAndTheirOwnFinishes() throws {
        let island = DeviceProfile.Cutout(shape: .island, width: 94, height: 37, top: 14)
        for (id, older) in [("iphone-18-pro", "iphone-17-pro"), ("iphone-18-pro-max", "iphone-17-pro-max")] {
            let model = try XCTUnwrap(bundled.model(id: id), id)
            let previous = try XCTUnwrap(bundled.model(id: older), older)
            // Apple lists the same screens and the same body sizes as the 17 Pros.
            XCTAssertEqual([model.pixelWidth, model.pixelHeight], [previous.pixelWidth, previous.pixelHeight], id)
            XCTAssertEqual(model.ppi, 460, id)
            XCTAssertEqual([model.cornerRadius, model.border, model.band],
                           [previous.cornerRadius, previous.border, previous.band], id)
            XCTAssertEqual(model.cutout, island, id)
            XCTAssertLessThan(try XCTUnwrap(model.cutout).width, try XCTUnwrap(previous.cutout).width, id)
            XCTAssertEqual(bundled.finishes(for: model).map(\.name), ["Black", "Silver", "Glacier", "Burgundy"], id)
            XCTAssertTrue(bundled.models(of: .iPhone).contains(model), "offered in the Model menu")
        }
        XCTAssertEqual(bundled.finish(id: "glacier")?.hex, "#A3B1C4")
        XCTAssertEqual(bundled.finish(id: "burgundy")?.hex, "#2E0F14")
        XCTAssertEqual(bundled.model(id: "iphone-18-pro-max")?.name, "iPhone 18 Pro Max")
        XCTAssertNil(bundled.models.first { $0.name == "iPhone 18" || $0.id == "iphone-18" }, "the standard iPhone 18 isn't out")
    }

    func testScreensShared18And17ProsStillDetectAs17Pros() {
        // Neither USB capture nor iPhone Mirroring says which model is connected, only the screen
        // size, so the far more common 17 Pro frames stay the automatic choice. The 18 Pros are
        // picked from the Model menu.
        XCTAssertEqual(bundled.match(width: 1206, height: 2622)?.id, "iphone-17-pro")
        XCTAssertEqual(bundled.match(width: 2868, height: 1320)?.id, "iphone-17-pro-max")
        XCTAssertEqual(bundled.match(width: 603, height: 1311, kind: .iPhone)?.id, "iphone-17-pro", "scaled stream")
        XCTAssertEqual(bundled.match(width: 660, height: 1434, kind: .iPhone)?.id, "iphone-17-pro-max", "scaled stream")
    }

    func testOriginalFinishesKeepTheirColoursAndOldSavedNames() throws {
        let black = try XCTUnwrap(bundled.finish(id: "black"))
        XCTAssertEqual([black.red, black.green, black.blue], [0.2, 0.2, 0.215])
        // Settings saved before finishes had IDs stored the old enum's names.
        for (name, id) in [("Black", "black"), ("Silver", "silver"), ("Natural", "natural"),
                           ("Desert", "desert"), ("Deep blue", "deep-blue"), ("Orange", "orange")] {
            XCTAssertEqual(bundled.finish(id: name)?.id, id, name)
        }
        let orange = try XCTUnwrap(bundled.finish(id: "orange"))
        XCTAssertEqual([orange.red, orange.green, orange.blue], [0.87, 0.47, 0.2])
    }

    func testModelsOfferTheirOwnFinishesOrTheDefaults() throws {
        let pro = try XCTUnwrap(bundled.model(id: "iphone-17-pro-max"))
        XCTAssertEqual(bundled.finishes(for: pro).map(\.id), pro.finishes)
        let generic = DeviceProfile.generic(width: 1000, height: 2200)
        XCTAssertEqual(bundled.finishes(for: generic).map(\.id), bundled.defaultFinishes)
    }

    func testUserCatalogAddsAndOverrides() throws {
        let user = try catalog("""
        {"finishes": [{"id": "custom-sunset", "name": "Sunset", "color": "#FF8800"},
                      {"id": "black", "name": "Black", "color": "#000000"}],
         "models": [\(phoneJSON),
                    {"id": "iphone-16", "name": "iPhone 16 (mine)", "family": "iPhone", "pixelWidth": 1179,
                     "pixelHeight": 2556, "scale": 3, "ppi": 460, "cornerRadius": 55, "border": 20, "band": 6,
                     "buttons": {"layout": "phone"}}]}
        """)
        let merged = bundled.merging(user)

        // New models go first so they win automatic matching for their resolution.
        XCTAssertEqual(merged.models.first?.id, "custom-my-pro")
        XCTAssertEqual(merged.match(width: 1206, height: 2622)?.id, "custom-my-pro")
        XCTAssertEqual(merged.models.count, bundled.models.count + 1)

        // Overrides replace in place.
        let index = try XCTUnwrap(bundled.models.firstIndex { $0.id == "iphone-16" })
        XCTAssertEqual(merged.models[index + 1].name, "iPhone 16 (mine)")
        XCTAssertNil(merged.models[index + 1].cutout)
        XCTAssertEqual(merged.models[index + 1].buttons, .phone(actionButton: false, cameraControl: false))
        XCTAssertEqual(merged.finish(id: "black")?.red, 0)
        XCTAssertEqual(merged.finishes.last?.id, "custom-sunset")

        let added = try XCTUnwrap(merged.model(id: "custom-my-pro"))
        XCTAssertEqual(added.pixelWidth, 1206, "stored portrait")
        XCTAssertEqual(added.basedOn, "iphone-17-pro")
        XCTAssertNil(merged.model(id: "iphone-17-pro")?.basedOn, "built-in models are not based on anything")
        XCTAssertEqual(merged.finishes(for: added).map(\.name), ["Orange", "Sunset"])

        // The bundled catalog itself is untouched.
        XCTAssertEqual(bundled.match(width: 1206, height: 2622)?.id, "iphone-17-pro")
    }

    func testEmptyUserCatalogChangesNothing() throws {
        XCTAssertEqual(bundled.merging(try catalog("{}")), bundled)
    }

    func testMeasuredCutoutDrivesTheFrame() throws {
        let profile = try XCTUnwrap(bundled.merging(try catalog("{\"models\": [\(phoneJSON)]}")).model(id: "custom-my-pro"))
        let layout = FrameLayout(profile: profile, style: .device)
        let cutout = try XCTUnwrap(layout.cutout)
        XCTAssertEqual(cutout.rect.width, 300)
        XCTAssertEqual(cutout.rect.height, 105)
        XCTAssertEqual(cutout.radius, 36)
        XCTAssertEqual(Double(cutout.rect.minY - layout.screen.rect.minY), 42, accuracy: 0.001)
        XCTAssertEqual(Double(cutout.rect.midX), Double(layout.screen.rect.midX), accuracy: 0.001)

        var notch = profile
        notch.cutout = DeviceProfile.Cutout(shape: .notch, width: 162, height: 33, top: 50)
        let notchBox = try XCTUnwrap(FrameLayout(profile: notch, style: .device).cutout)
        XCTAssertEqual(notchBox.radius, 33 * 3 * 0.62, accuracy: 0.0001, "default notch curve")
        XCTAssertEqual(notchBox.rect.maxY - layout.screen.rect.minY, 99, "a notch ignores top")
    }

    func testCatalogRoundTripsThroughJSON() throws {
        let decoded = try DeviceCatalog.decode(bundled.encoded())
        XCTAssertEqual(decoded, bundled)
        let finish = DeviceFinish(id: "x", name: "X", red: 0.123, green: 0.5, blue: 1)
        let roundTripped = try JSONDecoder().decode(DeviceFinish.self, from: JSONEncoder().encode(finish))
        XCTAssertEqual(roundTripped, finish, "colours that hex can't hold are stored as components")
        XCTAssertEqual(DeviceFinish(id: "y", name: "Y", hex: "#FF8800")?.hex, "#FF8800")
    }

    func testPastedHexCodesAreRead() {
        XCTAssertEqual(DeviceFinish.normalizedHex("#1f2a44"), "#1F2A44")
        XCTAssertEqual(DeviceFinish.normalizedHex("  1F2A44\n"), "#1F2A44")
        XCTAssertEqual(DeviceFinish.normalizedHex("0x1F2A44"), "#1F2A44")
        XCTAssertEqual(DeviceFinish.normalizedHex("#fa4"), "#FFAA44")
        for bad in ["", "#", "#12345", "#1234567", "#GGGGGG", "+FFFFF", "# 1F2A44", "orange"] {
            XCTAssertNil(DeviceFinish.normalizedHex(bad), bad)
        }
    }

    func testBrokenCatalogsAreRejectedWithAReason() {
        XCTAssertThrowsError(try catalog("{\"version\": 2}")) { error in
            XCTAssertEqual(error as? DeviceCatalog.CatalogError, .newerVersion(2))
        }
        XCTAssertThrowsError(try catalog("{\"finishes\": [{\"id\": \"a\", \"name\": \"A\", \"color\": \"orange\"}]}"))
        XCTAssertThrowsError(try catalog("{\"finishes\": [{\"id\": \"a\", \"name\": \"A\", \"color\": [1, 2, 3]}]}"))
        XCTAssertThrowsError(try catalog(phoneJSON.replacingOccurrences(of: "\"phone\", \"action", with: "\"flip\", \"action")
            .wrappedAsModels))
        XCTAssertThrowsError(try catalog(phoneJSON.replacingOccurrences(of: "\"band\": 7.9", with: "\"band\": 20")
            .wrappedAsModels)) { error in
            guard case .invalidModel(let id, _)? = error as? DeviceCatalog.CatalogError else {
                return XCTFail("expected invalidModel, got \(error)")
            }
            XCTAssertEqual(id, "custom-my-pro")
        }
    }

    func testKindsKeepTheirOwnFrames() {
        XCTAssertTrue(bundled.models(of: .iPad).allSatisfy { $0.family == .iPad })
        XCTAssertTrue(bundled.models(of: .iPad).contains { $0.id == "ipad-pro-13-m4" })
        XCTAssertTrue(bundled.models(of: .iPad).contains { $0.id == "ipad-pro-11-m4" })
        XCTAssertTrue(bundled.models(of: .iPad).contains { $0.id == "ipad-mini" })
        XCTAssertNil(bundled.match(width: 2064, height: 2752, kind: .iPhone))
        XCTAssertEqual(bundled.resolve(width: 1179, height: 2556, kind: .iPad).family, .iPad)
        XCTAssertEqual(bundled.resolve(width: 1000, height: 1300, kind: .iPad).id, "generic-tablet")
        XCTAssertEqual(DeviceKind(.iPad), .iPad)
        XCTAssertEqual(DeviceKind.allCases, [.iPhone, .iPad])
    }

    func testAPictureCanBeFramedAsEitherKind() {
        // A picture no model matches, such as a cropped screenshot, reads as a tablet by its shape.
        XCTAssertEqual(bundled.resolve(width: 1600, height: 2000, choosing: nil).id, "generic-tablet")
        // Choosing iPhone must offer iPhone frames for it rather than staying on iPad.
        let phone = bundled.resolve(width: 1600, height: 2000, choosing: .iPhone)
        XCTAssertEqual(phone.family, .iPhone)
        XCTAssertEqual(phone.id, bundled.models(of: .iPhone).first?.id)
        // A recognised screenshot keeps its own model while the choice agrees with it.
        XCTAssertEqual(bundled.resolve(width: 1206, height: 2622, choosing: nil).family, .iPhone)
        XCTAssertEqual(bundled.resolve(width: 1206, height: 2622, choosing: .iPhone),
                       bundled.resolve(width: 1206, height: 2622))
        XCTAssertEqual(bundled.resolve(width: 1206, height: 2622, choosing: .iPad).family, .iPad)
    }

    func testTheKindChoiceFollowsRecognisedPictures() {
        // Nothing chosen stays that way.
        XCTAssertNil(bundled.kind(nil, keptForPictureWidth: 1600, height: 2000))
        // An unrecognised picture keeps the choice, so a batch needs it made once.
        XCTAssertEqual(bundled.kind(.iPhone, keptForPictureWidth: 1600, height: 2000), .iPhone)
        XCTAssertEqual(bundled.kind(.iPhone, keptForPictureWidth: 0, height: 0), .iPhone)
        // A real screenshot of the chosen kind keeps it; one of the other kind decides for itself.
        XCTAssertEqual(bundled.kind(.iPhone, keptForPictureWidth: 1206, height: 2622), .iPhone)
        XCTAssertNil(bundled.kind(.iPhone, keptForPictureWidth: 2064, height: 2752))
        XCTAssertNil(bundled.kind(.iPad, keptForPictureWidth: 2622, height: 1206))
    }

    func testOldCatalogJSONStillDecodes() throws {
        let old = try catalog("{\"version\": 1, \"models\": [\(phoneJSON)]}")
        XCTAssertEqual(old.models.first?.family, .iPhone)
    }
}

private extension String {
    var wrappedAsModels: String { "{\"models\": [\(self)]}" }
}
