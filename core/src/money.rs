//! Shares, balances and "settle up" per expense pool, derived from the
//! pool's expenses and settlements and never stored
//! (`docs/01-deappje/06-object-types.md`; the scope ledger's "Expense
//! pools settled independently"). Whole minor units throughout, so the
//! shares of an expense always sum to its amount and the balances of a
//! pool always sum to zero.
//!
//! **Shares.** `exact`: each participant's own amount. `equal` and
//! `weights` (equal is every weight 1; a ticket is equal): a participant
//! gets `amount × weight / total weight` rounded down, and the minor units
//! left over, fewer than there are participants, go one each to the
//! participants with the largest remainder of that division, ties to the
//! lower user id. So 10.00 among three is 3.34, 3.33, 3.33 with the 3.34
//! on the lowest id, on every device.
//!
//! **Balances**, per currency (nothing is converted): `net = paid − share
//! + sent − received`; positive is owed money, negative owes it.
//!
//! **Settle up.** While anyone owes: the one who owes most pays the one
//! who is owed most (ties to the lower user id) the smaller of the two
//! amounts. At most one payment fewer than there are people, and after
//! them every balance is zero.
//!
//! **Archivable**: the pool has at least one expense or settlement, every
//! balance in it is zero, it is not archived yet and it is not the group's
//! general pool, which every expense without a pool of its own needs.

use std::collections::BTreeMap;

use uuid::Uuid;

use crate::facade::{ObjectBody, ObjectView};
use crate::ids;
use crate::schema::Object as _;
use crate::types::{Expense, Split};

/// What one participant bears of an expense.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct ExpenseShare {
    /// The participant.
    pub user_id: Uuid,
    /// Their share, in minor units.
    pub amount: i64,
}

/// One person's standing in a pool, in one currency.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct Balance {
    /// The person.
    pub user_id: Uuid,
    /// What they paid for expenses.
    pub paid: i64,
    /// What they bear of the expenses.
    pub share: i64,
    /// What they handed others in settlements.
    pub sent: i64,
    /// What others handed them in settlements.
    pub received: i64,
    /// `paid − share + sent − received`: positive is owed, negative owes.
    pub net: i64,
}

/// A payment that would settle part of a pool: `from` pays `to`.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct Transfer {
    /// Who pays.
    pub from: Uuid,
    /// Who is paid.
    pub to: Uuid,
    /// How much, in minor units.
    pub amount: i64,
}

/// A pool's standing in one currency.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct CurrencyBalances {
    /// ISO 4217.
    pub currency: String,
    /// The sum of the pool's expenses in it.
    pub total: i64,
    /// Everyone who paid, shared, sent or received in it, by user id.
    pub balances: Vec<Balance>,
    /// The payments that would bring every balance to zero.
    pub settle_up: Vec<Transfer>,
}

/// A pool with its balances.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct PoolBalances {
    /// The pool.
    pub pool_id: Uuid,
    /// Its title.
    pub title: String,
    /// Whether it is archived.
    pub archived: bool,
    /// Whether it is the group's general pool.
    pub general: bool,
    /// How many expenses it holds.
    pub expenses: u32,
    /// How many settlements it holds.
    pub settlements: u32,
    /// Whether every balance in it is zero.
    pub settled: bool,
    /// Whether the shell may offer to archive it (see the module).
    pub archivable: bool,
    /// Its standing per currency, by currency code.
    pub currencies: Vec<CurrencyBalances>,
    /// Expenses and settlements left out because their value breaks the
    /// type's invariants (a writer that is not this core): shown, not
    /// counted.
    pub skipped: Vec<Uuid>,
}

/// The shares of an expense, in the order of its participants; none when
/// the expense breaks its invariants (no participant, exact shares that do
/// not sum to the amount).
pub fn shares(expense: &Expense) -> Option<Vec<ExpenseShare>> {
    expense.validate().ok()?;
    if expense.split == Split::Exact {
        return Some(expense.participants.iter().map(|p| ExpenseShare { user_id: p.user_id, amount: p.share }).collect());
    }
    let weight = |share: i64| if expense.split == Split::Weights { share as i128 } else { 1 };
    let total: i128 = expense.participants.iter().map(|p| weight(p.share)).sum();
    let amount = expense.amount as i128;
    let mut out: Vec<ExpenseShare> = expense.participants.iter().map(|p| ExpenseShare { user_id: p.user_id, amount: (amount * weight(p.share) / total) as i64 }).collect();
    let mut left = expense.amount - out.iter().map(|s| s.amount).sum::<i64>();
    // The largest remainders first, ties to the lower user id.
    let mut order: Vec<(i128, Uuid, usize)> = expense.participants.iter().enumerate().map(|(i, p)| (amount * weight(p.share) % total, p.user_id, i)).collect();
    order.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    for (_, _, i) in order {
        if left == 0 {
            break;
        }
        out[i].amount += 1;
        left -= 1;
    }
    Some(out)
}

/// The shares of an expense as a form shows them before it is saved: in
/// the order of its participants, empty while the expense breaks its
/// invariants (no participant yet, exact shares that do not sum to the
/// amount).
#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
pub fn split_expense(expense: Expense) -> Vec<ExpenseShare> {
    shares(&expense).unwrap_or_default()
}

/// The payments that clear a set of balances (see the module).
pub fn settle_up(balances: &[Balance]) -> Vec<Transfer> {
    let mut net: BTreeMap<Uuid, i64> = balances.iter().filter(|b| b.net != 0).map(|b| (b.user_id, b.net)).collect();
    let mut out = Vec::new();
    loop {
        // The map is in user id order; `min_by_key` keeps the first of
        // equals and `max_by_key` the last, so the creditors are read
        // backwards and both ties go to the lower id.
        let debtor = net.iter().filter(|(_, n)| **n < 0).min_by_key(|(_, n)| **n).map(|(u, n)| (*u, *n));
        let creditor = net.iter().rev().filter(|(_, n)| **n > 0).max_by_key(|(_, n)| **n).map(|(u, n)| (*u, *n));
        let (Some((from, owes)), Some((to, owed))) = (debtor, creditor) else { return out };
        let amount = owed.min(-owes);
        out.push(Transfer { from, to, amount });
        for (user, change) in [(from, amount), (to, -amount)] {
            let n = net.get_mut(&user).expect("picked from the map");
            *n += change;
            if *n == 0 {
                net.remove(&user);
            }
        }
    }
}

#[derive(Default)]
struct Tally {
    total: i64,
    people: BTreeMap<Uuid, Balance>,
}

impl Tally {
    fn person(&mut self, user_id: Uuid) -> &mut Balance {
        self.people.entry(user_id).or_insert(Balance { user_id, paid: 0, share: 0, sent: 0, received: 0, net: 0 })
    }
}

/// One pool's balances from the group's objects; none when `pool` is not
/// a pool among them.
pub fn pool_balances(group_id: Uuid, objects: &[ObjectView], pool_id: Uuid) -> Option<PoolBalances> {
    let pool = objects.iter().find(|o| o.id == pool_id)?;
    let ObjectBody::ExpensePool(body) = &pool.body else { return None };
    let mut tallies: BTreeMap<String, Tally> = BTreeMap::new();
    let (mut expenses, mut settlements, mut skipped) = (0, 0, Vec::new());
    for o in objects.iter().filter(|o| o.parent_id == Some(pool_id)) {
        match &o.body {
            ObjectBody::Expense(e) => {
                expenses += 1;
                let Some(shares) = shares(e) else {
                    skipped.push(o.id);
                    continue;
                };
                let tally = tallies.entry(e.currency.clone()).or_default();
                tally.total += e.amount;
                tally.person(e.paid_by).paid += e.amount;
                for s in shares {
                    tally.person(s.user_id).share += s.amount;
                }
            }
            ObjectBody::Settlement(s) => {
                settlements += 1;
                if s.validate().is_err() {
                    skipped.push(o.id);
                    continue;
                }
                let tally = tallies.entry(s.currency.clone()).or_default();
                tally.person(s.from).sent += s.amount;
                tally.person(s.to).received += s.amount;
            }
            _ => {}
        }
    }
    let currencies: Vec<CurrencyBalances> = tallies
        .into_iter()
        .map(|(currency, tally)| {
            let balances: Vec<Balance> = tally.people.into_values().map(|b| Balance { net: b.paid - b.share + b.sent - b.received, ..b }).collect();
            let settle_up = settle_up(&balances);
            CurrencyBalances { currency, total: tally.total, balances, settle_up }
        })
        .collect();
    let settled = currencies.iter().all(|c| c.balances.iter().all(|b| b.net == 0));
    let general = pool_id == ids::general_pool(group_id);
    skipped.sort();
    Some(PoolBalances {
        pool_id,
        title: body.title.clone(),
        archived: body.archived,
        general,
        expenses,
        settlements,
        settled,
        archivable: settled && expenses + settlements > 0 && skipped.is_empty() && !body.archived && !general,
        currencies,
        skipped,
    })
}

/// Every pool of the group with its balances: the general pool first, then
/// the open pools, then the archived ones, each oldest first.
pub fn all_pool_balances(group_id: Uuid, objects: &[ObjectView]) -> Vec<PoolBalances> {
    let mut pools: Vec<&ObjectView> = objects.iter().filter(|o| matches!(o.body, ObjectBody::ExpensePool(_))).collect();
    let general = ids::general_pool(group_id);
    pools.sort_by_key(|o| (o.id != general, matches!(&o.body, ObjectBody::ExpensePool(p) if p.archived), o.authored_at_ms, o.id));
    pools.into_iter().filter_map(|o| pool_balances(group_id, objects, o.id)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{ExpenseKind, ExpensePool, Participant, Settlement};

    const G: Uuid = Uuid::from_u128(0x6000);

    fn user(n: u128) -> Uuid {
        Uuid::from_u128(n)
    }

    fn expense(amount: i64, paid_by: u128, split: Split, participants: &[(u128, i64)]) -> Expense {
        Expense { amount, currency: "EUR".into(), paid_by: user(paid_by), participants: participants.iter().map(|(u, share)| Participant { user_id: user(*u), share: *share }).collect(), split, description: "x".into(), ..Default::default() }
    }

    fn amounts(e: &Expense) -> Vec<i64> {
        shares(e).expect("valid").into_iter().map(|s| s.amount).collect()
    }

    fn obj(id: u128, parent: Option<Uuid>, at: i64, body: ObjectBody) -> ObjectView {
        ObjectView { id: Uuid::from_u128(id), parent_id: parent, author: user(1), authored_at_ms: at, edited_at_ms: at, seq: 1, pending: false, body }
    }

    #[test]
    fn equal_shares_sum_to_the_amount_and_the_odd_cents_go_to_the_lower_ids() {
        assert_eq!(amounts(&expense(1000, 1, Split::Equal, &[(1, 0), (2, 0), (3, 0)])), vec![334, 333, 333]);
        // The order of the list does not decide: the lower id does.
        assert_eq!(amounts(&expense(1000, 1, Split::Equal, &[(3, 0), (2, 0), (1, 0)])), vec![333, 333, 334]);
        assert_eq!(amounts(&expense(1001, 1, Split::Equal, &[(3, 0), (1, 0), (2, 0)])), vec![333, 334, 334]);
        assert_eq!(amounts(&expense(1, 1, Split::Equal, &[(1, 0), (2, 0), (3, 0)])), vec![1, 0, 0]);
        assert_eq!(amounts(&expense(900, 1, Split::Equal, &[(1, 0), (2, 0), (3, 0)])), vec![300, 300, 300]);
        assert_eq!(amounts(&Expense { kind: ExpenseKind::Ticket, ..expense(10000, 1, Split::Equal, &[(1, 0), (2, 0), (3, 0)]) }), vec![3334, 3333, 3333], "a ticket is an equal split");
        for amount in 1..200 {
            for n in 1..8u128 {
                let people: Vec<(u128, i64)> = (1..=n).map(|u| (u, 0)).collect();
                let got = amounts(&expense(amount, 1, Split::Equal, &people));
                assert_eq!(got.iter().sum::<i64>(), amount);
                assert!(got.iter().max().unwrap() - got.iter().min().unwrap() <= 1, "{amount} among {n}: {got:?}");
            }
        }
    }

    #[test]
    fn weighted_shares_go_by_the_largest_remainder() {
        // 100 by 1:2 is 33.33 and 66.67: the cent goes to the larger remainder.
        assert_eq!(amounts(&expense(100, 1, Split::Weights, &[(1, 1), (2, 2)])), vec![33, 67]);
        // 10 by 1:1:2 is 2.5, 2.5, 5: one unit over, equal remainders, the lower id.
        assert_eq!(amounts(&expense(10, 1, Split::Weights, &[(1, 1), (2, 1), (3, 2)])), vec![3, 2, 5]);
        assert_eq!(amounts(&expense(10, 1, Split::Weights, &[(2, 1), (1, 1), (3, 2)])), vec![2, 3, 5]);
        assert_eq!(amounts(&expense(1000, 1, Split::Weights, &[(1, 3), (2, 3), (3, 1)])), vec![429, 428, 143]);
        // Sums that would overflow 64 bits in the multiplication.
        let big = amounts(&expense(i64::MAX, 1, Split::Weights, &[(1, i64::MAX / 2), (2, i64::MAX / 2), (3, 1)]));
        assert_eq!(big.iter().sum::<i64>(), i64::MAX);
        for amount in [1, 7, 99, 100, 101, 12345] {
            let got = amounts(&expense(amount, 1, Split::Weights, &[(1, 5), (2, 3), (3, 2), (4, 7)]));
            assert_eq!(got.iter().sum::<i64>(), amount, "{got:?}");
        }
    }

    #[test]
    fn exact_shares_are_the_participants_own_and_an_invalid_expense_has_none() {
        assert_eq!(amounts(&expense(1000, 1, Split::Exact, &[(1, 250), (2, 750), (3, 0)])), vec![250, 750, 0]);
        assert_eq!(shares(&expense(1000, 1, Split::Exact, &[(1, 250), (2, 700)])), None);
        assert_eq!(shares(&expense(1000, 1, Split::Equal, &[])), None);
        assert_eq!(shares(&expense(1000, 1, Split::Weights, &[(1, 0), (2, 1)])), None);
        assert_eq!(shares(&expense(0, 1, Split::Equal, &[(1, 0)])), None);
    }

    #[test]
    fn settle_up_pairs_the_largest_debtor_with_the_largest_creditor() {
        let balance = |u: u128, net: i64| Balance { user_id: user(u), paid: 0, share: 0, sent: 0, received: 0, net };
        assert_eq!(settle_up(&[balance(1, 700), balance(2, -300), balance(3, -400)]), vec![Transfer { from: user(3), to: user(1), amount: 400 }, Transfer { from: user(2), to: user(1), amount: 300 }]);
        // Ties go to the lower id on both sides.
        assert_eq!(
            settle_up(&[balance(1, 500), balance(2, 500), balance(3, -500), balance(4, -500)]),
            vec![Transfer { from: user(3), to: user(1), amount: 500 }, Transfer { from: user(4), to: user(2), amount: 500 }]
        );
        assert_eq!(
            settle_up(&[balance(1, 900), balance(2, 100), balance(3, -600), balance(4, -400)]),
            vec![Transfer { from: user(3), to: user(1), amount: 600 }, Transfer { from: user(4), to: user(1), amount: 300 }, Transfer { from: user(4), to: user(2), amount: 100 }]
        );
        assert!(settle_up(&[balance(1, 0), balance(2, 0)]).is_empty());
        // Whatever the balances, the payments clear them in fewer than there are people.
        let mut seed = 7u64;
        for _ in 0..200 {
            let mut balances = Vec::new();
            let mut sum = 0;
            for u in 1..=6 {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                let net = (seed >> 40) as i64 % 1000 - 500;
                sum += net;
                balances.push(balance(u, net));
            }
            balances.push(balance(7, -sum));
            let transfers = settle_up(&balances);
            assert!(transfers.len() < balances.len());
            let mut net: BTreeMap<Uuid, i64> = balances.iter().map(|b| (b.user_id, b.net)).collect();
            for t in &transfers {
                assert!(t.amount > 0);
                *net.get_mut(&t.from).unwrap() += t.amount;
                *net.get_mut(&t.to).unwrap() -= t.amount;
            }
            assert!(net.values().all(|n| *n == 0), "{balances:?} {transfers:?}");
        }
    }

    #[test]
    fn a_pool_is_balanced_per_currency_and_archivable_once_settled() {
        let general = ids::general_pool(G);
        let ski = Uuid::from_u128(43);
        let pool = |id: Uuid, at: i64, title: &str, archived: bool| ObjectView { id, ..obj(0, None, at, ObjectBody::ExpensePool(ExpensePool { title: title.into(), archived })) };
        let mut objects = vec![
            pool(ski, 5, "Ski", false),
            pool(general, 9, "General", false),
            pool(Uuid::from_u128(44), 1, "Old", true),
            // Ski: 1 pays 90.00 for three; 2 pays 30.00 by weights 1:2 for 2 and 3; 3 pays 10 USD for 1.
            obj(100, Some(ski), 10, ObjectBody::Expense(expense(9000, 1, Split::Equal, &[(1, 0), (2, 0), (3, 0)]))),
            obj(101, Some(ski), 11, ObjectBody::Expense(expense(3000, 2, Split::Weights, &[(2, 1), (3, 2)]))),
            obj(102, Some(ski), 12, ObjectBody::Expense(Expense { currency: "USD".into(), ..expense(1000, 3, Split::Exact, &[(1, 1000)]) })),
            // A value this core would never write: left out and named.
            obj(103, Some(ski), 13, ObjectBody::Expense(expense(500, 1, Split::Exact, &[(1, 100)]))),
            obj(104, Some(general), 14, ObjectBody::Expense(expense(600, 1, Split::Equal, &[(1, 0), (2, 0)]))),
        ];
        let all = all_pool_balances(G, &objects);
        assert_eq!(all.iter().map(|p| p.title.as_str()).collect::<Vec<_>>(), vec!["General", "Ski", "Old"], "the general pool, the open ones, the archived");
        let found = pool_balances(G, &objects, ski).unwrap();
        assert_eq!(found, all[1]);
        assert_eq!((found.expenses, found.settlements, found.settled, found.archivable, found.general), (4, 0, false, false, false));
        assert_eq!(found.skipped, vec![Uuid::from_u128(103)]);
        assert_eq!(found.currencies.iter().map(|c| (c.currency.as_str(), c.total)).collect::<Vec<_>>(), vec![("EUR", 12000), ("USD", 1000)]);
        let eur = &found.currencies[0];
        let b = |u: u128, paid, share, net| Balance { user_id: user(u), paid, share, sent: 0, received: 0, net };
        assert_eq!(eur.balances, vec![b(1, 9000, 3000, 6000), b(2, 3000, 4000, -1000), b(3, 0, 5000, -5000)]);
        assert_eq!(eur.settle_up, vec![Transfer { from: user(3), to: user(1), amount: 5000 }, Transfer { from: user(2), to: user(1), amount: 1000 }]);
        assert_eq!(found.currencies[1].settle_up, vec![Transfer { from: user(1), to: user(3), amount: 1000 }]);

        // The payments it names, recorded, settle it; without the odd expense it is archivable.
        for (id, (currency, t)) in (200..).zip(found.currencies.iter().flat_map(|c| c.settle_up.iter().map(move |t| (c.currency.clone(), t.clone())))) {
            objects.push(obj(id, Some(ski), 20, ObjectBody::Settlement(Settlement { from: t.from, to: t.to, amount: t.amount, currency, date: 0 })));
        }
        let found = pool_balances(G, &objects, ski).unwrap();
        assert_eq!((found.settlements, found.settled, found.archivable), (3, true, false), "an expense it cannot count keeps it open");
        assert!(found.currencies.iter().all(|c| c.settle_up.is_empty() && c.balances.iter().all(|b| b.net == 0)));
        assert_eq!(found.currencies[0].balances[0], Balance { user_id: user(1), paid: 9000, share: 3000, sent: 0, received: 6000, net: 0 });
        objects.retain(|o| o.id != Uuid::from_u128(103));
        assert!(pool_balances(G, &objects, ski).unwrap().archivable);

        // The general pool is never archivable, an archived one is not again, an empty one has nothing to archive.
        objects.push(obj(300, Some(general), 30, ObjectBody::Settlement(Settlement { from: user(2), to: user(1), amount: 300, currency: "EUR".into(), date: 0 })));
        let found = pool_balances(G, &objects, general).unwrap();
        assert_eq!((found.settled, found.archivable, found.general), (true, false, true));
        let old = pool_balances(G, &objects, Uuid::from_u128(44)).unwrap();
        assert_eq!((old.settled, old.archivable, old.archived, old.currencies.len()), (true, false, true, 0));
        objects.push(pool(Uuid::from_u128(45), 40, "New", false));
        assert!(!pool_balances(G, &objects, Uuid::from_u128(45)).unwrap().archivable);
        assert_eq!(pool_balances(G, &objects, Uuid::from_u128(100)), None, "an expense is not a pool");
    }
}
