# Private book catalog on torrent

## Use it

Open the native Readest app with Tailscale connected. Add the HTTPS URL
shown by `tailscale serve status` for port 8443, with `/catalog.xml` appended.
Leave the catalog credentials and custom headers blank. Select a text
edition to download a book, a read-along to download text and narration
together, or an audiobook to stream the individual tracks in order.

For local-only use, choose a separate, signed-out reader profile with no
cloud or third-party sync. Importing a read-along copies all its audio
into the app. Leave automatic OPDS downloads off. Check the size before
importing a large edition.

## Publish

The agent stages a flat directory in
`/home/agent/work/projects/book-catalog/public` before the first boot.
The private project's README describes how to refresh it. No library
or catalog data goes into this flake. Keep the directory in place and
replace individual files atomically. If the catalog was absent at
boot, run `sudo systemctl start book-catalog.service` after publishing.
The same command restores the listener and HTTPS after the socket was
stopped. Starting only the socket will leave the phone without a route.
Symlinks in the publication path block startup. A successful HEAD request
for the root feed gates the first Serve session.

The publication format is [OPDS 1.2](https://specs.opds.io/opds-1.2).
The navigation feed is `catalog.xml`. The acquisition feeds are
`books.xml`, `read-along.xml` and `audiobooks.xml`. Omit empty sections
from navigation. Media filenames are the lowercase SHA-256 of the bytes
plus `.epub`, `.mp3` or `.m4b`. The hash supplies the ETag for range
requests, so publish changed bytes under a new name. Keep chapter links
in reading order with stable URLs so the player can remember a position.
Publish trusted books only. The server does not validate their contents.

## Access and recovery

The owner accepts access for every peer permitted by the existing
[Tailscale grants](https://tailscale.com/docs/features/tailscale-serve).
Revisit them before sharing torrent or adding members. The server does
no account checks. Never enable Funnel for this port. The host owns the
Unix socket, and only root and the agent group can connect directly.
The unprivileged worker has a private network, a read-only publication
directory and no access to the rest of the workspace. It serves only
GET and HEAD for the listed names. Up to 16 media transfers can run
at once. There is no additional listener on a LAN or public interface.

The operator can check
`systemctl status book-catalog{.socket,.service,-serve.service}` and
`tailscale serve status`. To take down just this HTTPS route, stop
`book-catalog-serve.service`. Starting it again brings back the foreground
Serve session. A reboot restores the declared configuration.

The agent can check the local endpoint without tailnet access.

```sh
curl -fsS --max-time 10 --unix-socket /run/book-catalog.sock http://localhost/catalog.xml -o /dev/null
```

The VM check uses a stand-in for the Serve command. Test real playback
on the phone after activation. Start an audiobook, seek across tracks,
pause, close and reopen it, then confirm it resumes at the saved position.
