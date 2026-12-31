# Photo attachments

Open HomeRoll and sign in before using either extension. Keep both **HomeRollMessages**
and **HomeRollFiles** when signing a sideloaded build. Both use the existing App Group.

- In Messages, tap **+ → HomeRoll**. Choose Recent, Favorites or an album.
  The magnifier searches filenames in the selected collection. Tap one photo
  to insert a JPEG into the draft. Tap Send yourself when ready.
- In HomeRoll settings, turn on **Show HomeRoll in Files**. If necessary,
  enable HomeRoll in **Files → Browse → … → Edit**. In Mail, choose
  **Attach File → Browse → HomeRoll**. Other document pickers can also browse it.

The extensions need a connection to Immich. They request visible timeline images,
including the edited preview, and export a JPEG up to 2048 pixels on its longest
side. The export strips source metadata including GPS. The filename can contain
part of the original filename. Videos, Live Photo motion and full-resolution
originals are outside this export path. Files may display an estimated size until
the JPEG is downloaded.

The provider rejects changes to Immich. Turning Files access off or signing out
requests removal of the location. Files may cache previously downloaded items,
and copies already attached or saved by another app remain there.

## Checks

Run the command at the top of `tools/test-attachments.swift` from the repository
root on macOS after creating the `build` directory. Generate the project with
`xcodegen generate` before building the HomeRoll scheme.

On a device, verify the following with a test account.

1. Confirm a visible edited photo appears, while archived, hidden, locked,
   trashed and video items do not appear. Check a second page and a filename search.
2. Insert a photo in Messages. Check the draft and discard it without sending.
3. Open Files from a Mail draft. Select a photo from an album, inspect the
   attachment, and discard the draft. Verify the source is unchanged.
4. Disable Files access, then sign out and switch accounts. Verify the old
   location is removed and Messages no longer lists the previous account.
5. Check a network failure and retry. Verify App Group access and extension
   registration again after SideStore re-signing.

CoreSimulator 27.3 failed to create read-only placeholders with EPERM in a test
domain. Simulator builds advertise write capability to allow placeholder creation.
All server mutation callbacks reject operations in every build. Device builds
advertise read access only and need a separate device check.
