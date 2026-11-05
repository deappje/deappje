import DeappjeCore
import Foundation
import Observation

/// One group's expense pools. Balances are the core's derivation and are
/// not shown until it exists.
@MainActor
@Observable
public final class MoneyModel: SectionModel {
    /// The general pool's id: every group has the one.
    public var generalPoolId: Uuid {
        core.generalPoolId(groupId: groupId)
    }

    /// The pools, the general pool first, the others oldest first.
    public var pools: [ObjectView] {
        let general = generalPoolId
        return snapshot.all(.expensePool).sorted { a, b in
            if (a.id == general) != (b.id == general) { return a.id == general }
            return GroupSnapshot.oldestFirst(a, b)
        }
    }
}
