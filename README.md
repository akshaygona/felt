# Felt

A poker coach for one iPhone. Record a hand and see the best move at once, practise without limit against solver play, and track money in and out.

![Entering a card, the best move on the flop, a graded question, a chart, and the practice menu](docs/screens.png)

No account, no server, no ads. Everything is calculated and stored on the phone.

**For practice at home.** Casinos and real-money poker sites ban advice during play.

## What it does

**Play.** Give each chip colour a value, set the blinds, add players in seat order, and save it all as a preset. Then record the hand as it happens: tap a suit, tap a rank, tap what each player does. On your turn the best move is one big button, with the chips to pick up. Tap a seat to skip to it. Undo goes back as far as you like.

**Practice.** Five drills that never run out, all graded by the same solver:

- **Play hands:** whole hands at your number of players and stack size. Every decision is graded, with what it cost in big blinds.
- **Preflop:** quick questions, one after another, mostly close ones.
- **Charts:** what to do with every starting hand, from every seat.
- **Paint the range:** draw a chart from memory.
- **Numbers:** pot odds, outs, bluffs and combos.

Hands you miss come back later. The home screen shows your form and your most expensive leaks, each with a button to train it.

**Journey.** Money in, money out, the running total, results per hour by stakes, and how well you decide. Every hand is kept: replay it move by move, see where you gave money up, and add notes. Sessions can also be typed in by hand and exported as a spreadsheet.

## How good the advice is

- **Two players left: solved.** The phone works out near-perfect play for exactly this spot. On the turn and river, a perfect opponent could win only about 0.2% of the pot against it. On the flop the cards to come are sampled, so treat close calls as close. The tests compare it with an independent solver on 17 spots.
- **Three or more players: a strong estimate.** Nobody can solve these exactly. The app says so when it happens.
- **Before the flop: close to published charts.** With six players and 100 big blinds, the share of hands played is about 3 percentage points off published solver charts on average. Two gaps are known: the small blind raises too often when everyone folds to it (38% of hands, charts say about 27%), and hands that get re-raised fold about 10 points too rarely. At nine or ten players, rare spots are rougher.
- **The first answer** is there after about half a second and gives up less than 1% of the pot on average. It settles within a few seconds, and the move on the button only changes if it stops being a good one. Before the flop, a table of nine or ten with several players just calling can take two to four seconds.

It assumes that everyone plays well. Against people who call too much, bluff less and bet good hands bigger than it says.

## Put it on your iPhone

You need a Mac, a cable and a free Apple ID. About 15 minutes the first time. The iPhone needs iOS 17.4 or later.

1. **Mac:** download [AltServer](https://cdn.altstore.io/file/altstore/altserver/1_8_7.zip), unzip it, move it to Applications and open it. Its icon appears in the menu bar.
2. **Cable:** connect the iPhone, unlock it and tap **Trust**.
3. **Finder:** click the iPhone in the sidebar and turn on **Show this iPhone when on WiFi**.
4. **Mac:** click the AltServer icon, then **Install AltStore**, then your iPhone. Sign in with your Apple ID, its normal password and the code Apple sends you. AltStore says these go only to Apple. This installs a small app called AltStore, which puts other apps on the phone and keeps them alive.
5. **iPhone:** Settings > General > VPN & Device Management > your Apple ID > **Trust**.
6. **iPhone:** Settings > Privacy & Security > **Developer Mode** > on. The phone restarts.
7. **iPhone:** open [Felt.ipa](https://github.com/akshaygona/felt/releases/latest/download/Felt.ipa) in Safari and save it.
8. **iPhone:** open AltStore, go to **My Apps**, tap **+** and pick Felt.ipa. AltServer has to be running on the Mac, with both on the same Wi-Fi or joined by the cable.

**Every week.** With a free Apple ID, Apple stops the app after 7 days. AltStore renews it by itself when the Mac is on, AltServer is running and both are on the same Wi-Fi. To do it by hand, open AltStore and tap **Refresh All**. If it does run out, your data stays; just refresh.

**To update,** repeat steps 7 and 8 over the old app, with the same Apple ID. Do not delete the app first: that deletes your data.

**If the sign-in in step 4 fails** (often error -22410 or 503), Apple has changed something again. Sign in at [developer.apple.com/account](https://developer.apple.com/account) and accept any new terms, wait an hour, and try once more. If it still fails, use [Sideloadly](https://sideloadly.io) instead: connect the iPhone, drag Felt.ipa into its window, sign in, press Start, then do steps 5 and 6.

A paid Apple developer account ($99 a year) removes the weekly limit.

## Your data

Your tables, games and practice answers are plain files. Find them in the Files app under On My iPhone > Felt, and copy that folder to back them up.

## Change it

The code is Swift and SwiftUI with no other packages.

| Folder | What is in it |
|---|---|
| `Sources/PokerKit` | Cards, betting rules, solvers and advice. No screens |
| `Sources/FeltUI` | The three tabs |
| `App`, `project.yml` | The iPhone app around them |
| `UITests` | Taps through the real app in a simulator |

`swift test -c release -Xswiftc -enable-testing` runs the tests on any Mac, without Xcode. Every push to `main` builds the app and tests it in an iPhone simulator on GitHub. Pushing a tag such as `v1.1` publishes a new Felt.ipa.
