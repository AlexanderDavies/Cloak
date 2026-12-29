# Trying out offline delivery by hand

About 35 minutes, with two simulators: **Alice** on the iPhone 17 Pro Max and **Bob** on the iPhone 17 Pro. The steps that matter most come first, so stop wherever you like after step 6. None of this has been run yet.

## Before you start

**1. Is there a database from an unfinished build?** A build made on 29 December 2026 between about 12:00 and 13:15 stored the confirmations in a table that the finished app can't use. As far as the notes show, nobody ran one on these two simulators. Check before you install the new build, with both simulators open:

```bash
ls -lT "$(xcrun simctl get_app_container 'iPhone 17 Pro Max' com.cloak.app app)"/Cloak*
ls -lT "$(xcrun simctl get_app_container 'iPhone 17 Pro' com.cloak.app app)"/Cloak*
```

This shows when the installed app was built. It can't show a build that was replaced since, so these signs count too, in the new app: "Couldn't save new messages on this iPhone. Cloak will keep trying." stays, or step 1 works but the server's count never goes down.

If the time is in that range, or you see one of the signs: delete Cloak from that simulator and install it again. **This deletes that device's messages for good.** The other device keeps its own.

**2. Start everything**, from the repository's root. Docker must be running.

```bash
./dev.sh up
cd server && ./gradlew bootRun     # leave this terminal open; Ctrl+C is "stop the server" below
```

In another terminal (close Xcode first if it is open):

```bash
cd app && xcodegen generate && pod install && open Cloak.xcworkspace
```

Run the `Cloak` scheme on both simulators. In each, tick **Features > Face ID > Enrolled**, so that Cloak locks and stays signed in. **Features > Face ID > Matching Face** unlocks it. Sign in as `alice` and `bob`, password `dev-local-only`. Let each send the other a message, so that the chat exists on both.

**3. Know the server's count.** In a third terminal:

```bash
cd db
docker compose exec postgres psql -U cloak_owner -d cloak -c 'SELECT count(*) FROM encrypted_message'
```

Write the number down once both apps have been open for half a minute. This is the **starting count**. It may not be 0: messages for keys that were replaced stay for up to 30 days.

## The steps

**1. Live, and the server forgets.** Bob stays on his conversation list. Alice sends "one".
- Bob's list shows "one" without being touched. Alice's message goes from "Sending…" to "Sent".
- A few seconds later the count is the starting count again.

**2. The server goes away.** Stop the server. Alice sends "two", "three" and "four". Wait a full minute, then start the server again.
- After 3 seconds both phones show a quiet "Connecting…", with no red text about the connection.
- All three messages say "Waiting to send" the whole time, never "Not sent".
- Within about 30 seconds of the server being ready, "Connecting…" goes away and Bob gets the three, in order, each once. On Alice's phone only "four" says "Sent".

**3. Quitting while messages wait.** Stop the server. Alice sends "five" and "six", then quits Cloak (swipe it away in the app switcher). Open it again and unlock it, then start the server.
- Both still say "Waiting to send" after reopening.
- They then arrive at Bob in order, each once.

**4. Bob reinstalls while a message waits.** Stop the server. Alice sends "seven" and quits Cloak. Delete Cloak on Bob's simulator (this deletes his messages). Start the server, run the app on Bob's simulator from Xcode and sign in as `bob`. When his conversation list shows, open Alice's app.
- "seven" arrives at Bob, and Alice's message says "Sent".
- Alice's chat says that this person's security keys changed.

**5. A message that can't be opened, behind the lock.** Bob goes to the Home Screen; wait more than 60 seconds. Alice sends "eight". Then damage the server's copy, in the third terminal (in `db/`):

```bash
docker compose exec postgres psql -U cloak_owner -d cloak -c "UPDATE encrypted_message SET ciphertext = '\x00' WHERE recipient_sub = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'"
```

It must say `UPDATE` with 1 or more. Open Bob's app but **do not unlock it** for 10 seconds, and look at the count. Then unlock, on the conversation list.
- While it is locked, the count stays above the starting count: Bob hasn't been told, so the server's copy must stay.
- After the unlock, the bottom of the list says "1 message couldn't be opened on this device and was skipped." (more, if the update changed more).
- A few seconds later the count is the starting count again. The line stays until Bob opens another screen, and doesn't come back.

**6. "Not sent" and "Try again".** Make the server unable to store messages, in the third terminal (in `db/`):

```bash
docker compose exec postgres psql -U cloak_owner -d cloak -c 'REVOKE INSERT ON encrypted_message FROM cloak_app'
```

Alice sends "nine".
- The server closes Alice's connection on every try, and Cloak reconnects after about 1, 2, 4 and then 8 seconds. So for about a minute the message changes between "Sending…" and "Waiting to send", and "Connecting…" may show in between. That is right.
- After the fifth try it says "Not sent" with "Try again" under it. Alice's list marks the conversation with a red symbol and "Not sent: nine".

**Undo it, whatever happened** (same terminal):

```bash
docker compose exec postgres psql -U cloak_owner -d cloak -c 'GRANT INSERT ON encrypted_message TO cloak_app'
```

Tap "Try again".
- "nine" moves to the end of the chat with the new time. It may say "Waiting to send" for a while, because the next connection can be about 16 seconds away. Then it says "Sent" and arrives at Bob once.

**7. A slow, cancelled swipe back.** Bob opens the chat with Alice, then goes to the Home Screen, for less than 60 seconds this time. Alice sends "ten". Damage it and make it look like somebody else's, in the third terminal (in `db/`):

```bash
docker compose exec postgres psql -U cloak_owner -d cloak -c "UPDATE encrypted_message SET ciphertext = '\x00', sender_sub = 'somebody-else' WHERE recipient_sub = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'"
```

Bob opens the app, still in Alice's chat, and waits 10 seconds. Then drag slowly from the left edge, hold it halfway for 3 seconds, and let it slide back.
- Alice's chat says nothing about the message, and the count stays above the starting count, also after the cancelled swipe.
- Go back for real: the list now shows the line, and a few seconds later the count is the starting count.

**8. Leaving straight after sending.** Alice sends "eleven" and goes to the Home Screen at once.
- Bob gets it. When Alice comes back, it says "Sent".

**9. A text that is too long.** Run `python3 -c "print('x' * 40100)" | pbcopy` and paste it into Alice's message field.
- Send is disabled, and a line says "This message is too long. Shorten it to send."
- Clear the field, run `python3 -c "print('x' * 39000)" | pbcopy` and paste again: this one can be sent and arrives.

**10. The server is up, but its database is not.** In `db/`: `docker compose stop postgres`. Alice sends "twelve". Wait a full minute, then `docker compose start postgres`.
- "twelve" goes back and forth between "Sending…" and "Waiting to send", and "Connecting…" may show. It never says "Not sent".
- Within about 40 seconds of the database being back, it says "Sent" and Bob gets it once.

**11. The same, for a first message.** Delete Cloak on Alice's simulator (**this deletes her messages for good**), run it again from Xcode, sign in as `alice` and find `bob`, but send nothing yet. In `db/`: `docker compose stop postgres`. Alice sends "thirteen". Wait a full minute, then `docker compose start postgres`.
- "thirteen" says "Waiting to send" most of the time, now and then "Sending…". It never says "Not sent".
- Within about 40 seconds of the database being back, it says "Sent" and Bob gets it once.
- Look at it as a user: while only the keys are missing, "Connecting…" may not show. Is "Waiting to send" clear enough?

## What the simulators can't show

These need a real iPhone. The local setup can't serve one, because the app's local configuration points at `localhost` and Keycloak accepts connections from this Mac only. They have to wait for a server the iPhone can reach, before the first release.

- **Network changes:** airplane mode on and off, Wi-Fi to mobile data, a tunnel. Cloak should connect at once when the network returns, and notice within about 35 seconds that a connection has gone silent.
- **Time in the background:** iOS decides how long a message may still be sent after leaving the app. The simulator is not a fair test of that.
- **VoiceOver:** it says "Connecting…" once per outage, also when a chat is opened while disconnected; it says the count of unopened messages when it appears and rises; and it says both when they appear together.
- **iOS 17:** only iOS 26.5 is installed here. Check that the expiry time is read.
