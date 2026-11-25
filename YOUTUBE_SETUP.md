# YouTube Music sign-in

The BitChord port uses the original project's YouTube Music session flow. The main account screen no longer asks for a Google Cloud project, API key, test-user list or OAuth client ID.

1. Open the account button, then **Sign in with Google**.
2. Complete sign-in on Google's page.
3. In YouTube Music, select the personal or Brand channel containing the library you want.
4. Choose **Use this account**. The app stores that session in this device's Keychain.
5. Return to Library or Radio. Use the account menu to add another account, switch an existing session or select another channel.

Each login uses its own ephemeral cookie jar. Catalog requests preserve the selected Google account index and YouTube channel identity. Removing an account deletes its local session; it does not delete the Google account.

Sign-in has been confirmed on Mac and iPhone. The saved Mac account also survived a subsequent signed rebuild and relaunch. Mac builds should retain their Apple Development signing identity so Keychain access remains stable across updates. If Google refuses an embedded sign-in window, the app reports the failure instead of treating the account as connected.

The previous official read-only OAuth implementation remains in source for regression coverage, but is not the main account interface. Its previous Cloud setup instructions do not apply to the new sign-in screen.
