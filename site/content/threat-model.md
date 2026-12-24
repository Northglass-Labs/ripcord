## Threat model

Ripcord assumes that the hub, the relay and the network can be hostile. The table shows what each attacker can do and what each cannot.

| Attacker | Can | Cannot |
|---|---|---|
| A hub operator, or a compromised hub | See metadata: inbox and device IDs, timing and sizes, whether you approved or denied, and the names you gave your iPhone and your computers. Drop or delay requests, which fails closed. | Read a request. Inject a request the phone accepts. Forge or replay an answer: answers are bound to the request ID, the card hash and the expiry. |
| The relay operator (Northglass) | See what each push carries: the push token and capability, the hub's address, the random IDs of the inbox, the computer and the request, the expiry, the encrypted request when it fits, and timing. Drop pushes. Send a notification of its own for a real request, with its own text on the lock screen. | Read or forge a request or an answer. Get an answer from its own text: Approve on a notification the app did not write never answers, and the request waits in the app with its verified text. |
| A network attacker | Nothing beyond TLS metadata. | Read or change anything: requests are end-to-end encrypted and signed. |
| A thief with a locked phone | See that notifications arrive, subject to the iOS preview setting. | Approve. Unlock or Face ID is required, and the keys never leave the Secure Enclave. You can revoke the phone from your computer: `ripcord unpair <number or name>`, with the number or name from `ripcord devices`, or `ripcord unpair --all`. |
| Someone with your unlocked phone | Read the requests on it. Approve or deny the ones that need no Face ID or Touch ID. | Answer a critical request, or one sent with `--auth biometric`: each needs your Face ID or Touch ID, and the passcode doesn't replace it. |
| Someone who photographs a pairing QR code | Try to pair first. | Finish pairing: the command-line tool shows the phone's name and the code and waits for your yes, and the pairing slot is single-use and expires in 10 minutes. |
| A flood or a denial of service | Delay answers. | Cause an approval: limits apply, and failure is closed. |

### Out of scope: a compromised sender machine

An attacker who controls the computer that sends requests can send requests and read the answers. They can also pair a phone of their own, because that computer decides whose answers count. Ripcord does not defend against that: the sender is the agent's own machine.

That includes an agent that sets out to get around you: on its own computer it could pair a phone that it controls, and approve its own requests. Deny your agents the subcommands `setup`, `pair` and `unpair` of `ripcord`, and the folder `~/.config/ripcord` (or `$RIPCORD_HOME`, or `$XDG_CONFIG_HOME/ripcord`, when set), in their permission settings. That makes it harder, not impossible: to rule it out, let the question be asked where the agent can't reach, such as on the server that deploys.

### A missing answer is never a yes

If no answer arrives, because the request expired, the phone is offline or a hub dropped it, Ripcord never treats that as an approval. A request that does not verify is blocked, and its contents are never shown.
