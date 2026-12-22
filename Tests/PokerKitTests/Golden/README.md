Reference answers for the postflop solver, read by `PostflopTests`.

They were computed with [b-inary/postflop-solver](https://github.com/b-inary/postflop-solver) at commit
`9d1509fe5077d019825f833eed04b16d342dfda1`. That program is AGPL: only its numbers are here, none of its code, and it must never
ship with the app.

Two players, no rake, the first to act is `oop`. Money is in chips.

- `ev`, one per action: average final stack minus the stack at the start of the spot, pot included. Giving up is 0.
- `f`: how often a hand takes each action. `w`: range weight times how often the player's own earlier actions lead here.
- `oopEV` and `ipEV`: averages over the ranges. They add up to the pot.
- `exploitability`: what a perfect opponent gains, averaged over both players.
- Menu: a bet is that share of the pot. A raise goes to the bet faced plus that share of the pot after calling. Rounded to whole
  chips, never below the minimum raise, all-in when it is more than the stack. `allin` adds all-in. No limit on raises.

Equilibria are not unique: hands that earn the same with two actions may mix them differently in another correct solution.
