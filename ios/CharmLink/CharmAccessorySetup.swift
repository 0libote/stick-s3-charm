import AccessorySetupKit
import CoreBluetooth
import UIKit

@available(iOS 18.0, *)
final class CharmAccessorySetup {
    private let session = ASAccessorySession()
    private let service: CBUUID
    private let removed: (UUID) -> Void
    private var isActive = false
    private var pendingChoice: ((UUID?) -> Void)?
    private var chosenIdentifier: UUID?

    init(service: CBUUID, removed: @escaping (UUID) -> Void) {
        self.service = service
        self.removed = removed
        session.activate(on: .main) { [weak self] event in self?.handle(event) }
    }

    func choose(_ completion: @escaping (UUID?) -> Void) {
        pendingChoice = completion
        if isActive { showChoice() }
    }

    func cancelChoice() {
        pendingChoice = nil
        chosenIdentifier = nil
    }

    private func handle(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated:
            isActive = true
            if pendingChoice != nil { showChoice() }
        case .accessoryAdded:
            chosenIdentifier = event.accessory?.bluetoothIdentifier
        case .pickerDidDismiss:
            completeChoice(chosenIdentifier)
        case .accessoryRemoved:
            if let id = event.accessory?.bluetoothIdentifier { removed(id) }
        case .invalidated:
            isActive = false
            completeChoice(nil)
        default:
            break
        }
    }

    private func showChoice() {
        if let accessory = session.accessories.first(where: { $0.bluetoothIdentifier != nil }),
           let identifier = accessory.bluetoothIdentifier {
            completeChoice(identifier)
            return
        }
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothServiceUUID = service
        descriptor.bluetoothNameSubstring = "Charm"
        let item = ASPickerDisplayItem(
            name: "Stick S3 Charm",
            productImage: UIImage(systemName: "waveform.circle.fill") ?? UIImage(),
            descriptor: descriptor
        )
        session.showPicker(for: [item]) { [weak self] error in
            if error != nil { self?.completeChoice(nil) }
        }
    }

    private func completeChoice(_ identifier: UUID?) {
        let completion = pendingChoice
        cancelChoice()
        completion?(identifier)
    }
}
