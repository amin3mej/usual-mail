# Connecting Outlook or Microsoft 365: the app registration

Usual Mail connects Outlook.com and Microsoft 365 mailboxes by signing in with Microsoft in the Mac or iPhone app.
Microsoft gives mail only to apps registered with it, and a server you run yourself needs a registration of its own. You
make it once; your server remembers it for every Outlook mailbox after the first.

**Status, 2026-12-24: not tried with a real Microsoft account yet.** The steps follow Microsoft's documentation as read
that day (sources at the end), and the sign-in is tested against a stand-in for Microsoft made from the same pages.
Microsoft's pages change their wording from time to time.

A registration is free and holds no secret: its ID can't open anybody's mail. Your server never needs an address on the
internet for it, since Microsoft sends you back to the app you signed in from.

## What you need

A Microsoft account that belongs to a directory where you may register apps:

- **A work or school account**, if your organisation lets you. Many only let some people; then ask whoever looks after
  Microsoft 365 there, who can make the registration for you and give you its ID.
- **A personal account** (Outlook.com, Hotmail, Live) once it has a directory of its own. Since June 2024 Microsoft
  registers no app outside one. Signing up for Azure with the account makes one: it is free, and Microsoft asks for a
  payment card to do it.

The account you register the app with doesn't have to be the one whose mail you connect.

## 1. At Microsoft Entra

At [entra.microsoft.com](https://entra.microsoft.com):

1. Open **Entra ID**, **App registrations**, and choose **New registration**.
2. **Name:** what people see when they sign in, for example "Usual Mail".
3. **Supported account types:** **Any Entra ID Tenant + Personal Microsoft accounts**. It lets you connect mailboxes of
   any company, and personal ones. A registration for one organisation, or for personal accounts only, works too: see
   [below](#a-registration-for-some-accounts-only).
4. Choose **Register**, and copy the **Application (client) ID** from the page that opens.
5. Open **Authentication**, choose **Add Redirect URI**, then **Mobile and desktop applications**, and enter this
   address with your own ID in it. The app shows it ready to copy once you have pasted the ID there:

   ```
   msal<your application ID>://auth
   ```

   Choose exactly that platform. Under **Web** or **Single-page application** Microsoft refuses the sign-in.
6. Don't make a client secret, and don't add permissions: the app asks for what it needs as you sign in.

## 2. In the app

On the Mac: the plus under your inboxes, or **Settings**, **Accounts**, **Add a mailbox…**. On the iPhone:
**Settings**, **Accounts**. Choose **Outlook or Microsoft 365**, paste the ID, and choose **Sign in with Microsoft**.
Pick the account and accept what Microsoft lists:

| Microsoft's name | What for |
|---|---|
| `Mail.ReadWrite` | Reading your mail; marking it read, moving it to Archive or Deleted Items, adding categories |
| `Mail.Send` | Sending what you write |
| `User.Read` | Whose mailbox it is |
| `offline_access` | Staying connected while you are away |

The next Outlook mailbox needs no ID. The web dashboard and the `usual-mail` command can't sign in with Microsoft; they
show these inboxes like any other.

## When an administrator has to allow it

Many organisations let people use a new app only after an administrator has allowed it. Microsoft says so while you sign
in, and the app then offers **Copy the link for an administrator**. Send it to whoever looks after Microsoft 365 in your
organisation: they open it, sign in and accept, for everyone there. Their browser may say at the end that it can't open a
page. That is the address only the app understands, and the approval holds all the same. Then sign in again.

Microsoft also shows that the app's publisher isn't verified. That is true of every registration a person makes for their
own server.

## When Microsoft refuses

| What the app says | What to do |
|---|---|
| The registration doesn't know the address | Add the redirect address under **Mobile and desktop applications** (step 5) |
| The registration doesn't take this account | Its **Supported account types** are for others: change them, or make one as in step 3 |
| Microsoft doesn't know the registration | Check the ID: it is the **Application (client) ID**, not the object ID or the directory's |
| An administrator has to allow it | [Above](#when-an-administrator-has-to-allow-it) |

Some mistakes Microsoft shows on its own page, without sending you back. Close that window and choose **Use another app
registration…** to correct the ID.

An Outlook mailbox stays connected as long as it is used. After a new password, a new rule of your organisation, or 90
days with the server off, Microsoft asks for a new sign-in: the app shows the inbox needs you, and **Sign in with
Microsoft again** mends it. Its rules, history and settings stay.

## A registration for some accounts only

- **One organisation's** (**Single tenant only**): in the app, open **Only for one organisation?** and enter its
  **Directory (tenant) ID** or its domain.
- **Personal accounts only**: enter `consumers` in the same field.

## Taking the access back

Removing the inbox in Usual Mail forgets the access on your server. Microsoft keeps the permission on record until you
remove it: at [myapps.microsoft.com](https://myapps.microsoft.com) for a work account, at
[account.live.com/consent/Manage](https://account.live.com/consent/Manage) for a personal one. Deleting the registration
at Microsoft Entra ends the access of every mailbox connected with it.

## Sources

Read on 2026-12-24, at learn.microsoft.com under `/entra/identity-platform/`:
[registering an app](https://learn.microsoft.com/entra/identity-platform/quickstart-register-app),
[redirect addresses](https://learn.microsoft.com/entra/identity-platform/reply-url),
[a desktop app's registration](https://learn.microsoft.com/entra/identity-platform/scenario-desktop-app-registration),
[the authorization code flow](https://learn.microsoft.com/entra/identity-platform/v2-oauth2-auth-code-flow),
[refresh tokens](https://learn.microsoft.com/entra/identity-platform/refresh-tokens),
[an administrator's consent](https://learn.microsoft.com/entra/identity-platform/v2-admin-consent),
[publisher verification](https://learn.microsoft.com/entra/identity-platform/publisher-verification-overview),
[the end of apps without a directory](https://learn.microsoft.com/entra/identity-platform/reference-breaking-changes).
How the server does its part: [contract-sync.md](contract-sync.md#connecting-outlook-by-signing-in-with-microsoft).
