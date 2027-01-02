# LinkLog

One Safari button and one Mac app. Press the button on a LinkedIn page or a Naukri job, and it's saved:

- **LinkedIn:** a screenshot of the part you can see. Groq reads the text, and LinkLog files it as a post, profile, connection or other type.
- **Naukri:** the full job description, with title, company, location, experience, salary and skills.

- **Any job page:** paste the lines you like into the button's box, and LinkLog keeps them by job.

## Install

You need macOS 13 or later. No Apple Developer account is needed.

1. Open **LinkLog.dmg** and drag **LinkLog** into **Applications**.
2. Open the app once. It isn't notarized, so macOS blocks it the first time. Go to **System Settings > Privacy & Security** and click **Open Anyway**.
3. In Safari, go to **Settings > Advanced** and turn on "Show features for web developers". Then open the **Developer** tab and turn on "Allow unsigned extensions". Safari turns this off each time it quits, so repeat it after a restart.
4. In **Settings > Extensions**, turn on **LinkLog Capture**.
5. In LinkLog, open **LinkLog > Settings** and paste your own [Groq API key](https://console.groq.com/keys).

6. To find HR and senior people, also paste a [Serper key](https://serper.dev) there. Its site offered 2,500 free searches without a card on 1 January 2027.

To build it yourself on a Mac with Xcode, run `scripts/build-dmg.sh`.

## Use

1. In Safari, open a LinkedIn page or one Naukri job.
2. Click the LinkLog button in the toolbar. It saves straight away and says so. If Safari asks, allow access to the page.
3. Open LinkLog. **Saved** shows everything, **Jobs** shows job descriptions.

Saving the same Naukri job again refreshes it and keeps its status and note. A job also lists people you saved from LinkedIn whose headline names that company.

In the app you can search, filter by type, correct details, read a screenshot again, delete, and export to CSV.

## JD lines

Copy lines from a job page, click the LinkLog button, paste them into the box and press **Add lines**. **JD lines** in the app lists them by job, with a Copy button for each job and one for everything, so you can build a resume against them.

## Lists

Keep your own list of companies and list of job roles. Type or paste several at once, one per line.

## HR and senior people

With a Serper key saved, LinkLog searches Google for LinkedIn profiles of HR and senior people at the company of each saved job, and shows their names and links on the job. It uses two searches a job, for at most 15 jobs a day automatically; **Search again** is not limited. Turn off automatic searching in Settings.

These come from Google's results, so some may have moved on and some may be missing. Results that don't name the company are dropped. LinkLog doesn't open or read the profiles.

## What it picks out

| Page | Details |
| --- | --- |
| Post or feed | Author, headline, age, text, reactions, comments, reposts, for each post in view |
| Profile | Name, headline, location, connection degree |
| Connections list | Name, headline and connection date for each person in view |
| Company | Name |
| Messages, notifications, jobs, other | Full text only, searchable |

Groq also adds a short summary and topics.

LinkLog first reads the text on your Mac, so a capture is usable at once, then replaces that with Groq's reading. If Groq is busy, out of free quota or unreachable, it waits and tries again. Edits you save before Groq answers are kept.

The model is `qwen/qwen3.8-27b`, the image model Groq's docs listed on 1 January 2027. Its published limits were 10 requests a minute, 100 a day and 8,000 tokens a minute, so expect about one or two captures a minute. Groq retires models often; change the name in Settings if it stops working.

The on-device sorting expects LinkedIn in English. It was written from general knowledge of the layout and has not been tried on real pages, so expect to tune it in `Core/PageParser.swift`. The screenshot and all recognised text are always kept.

## People

Choose **People** at the top of the window for one list of everyone in your captures of connections, invitations, profiles and messages. Each row has an industry, a title, why you connected, your own label, a status and what you wrote to them. The list is grouped by industry, then title, and **Group by** offers every other way. You can filter, search, correct any of it, add a message by hand, and export to CSV.

Nothing is checked in the background. A status changes only when you capture a page that shows it:

| To record | Capture |
| --- | --- |
| A request you sent | My Network > Manage invitations > **Sent**, or the "Add a note" box before you press Send |
| That they accepted | My Network > **Connections**, sorted by recently added, or the person's profile |
| What you wrote | The "Add a note" box, or your conversation in Messaging |

- **Not accepted yet** means the request was still waiting on the date shown. LinkLog can't tell if someone ignored it.
- Your own messages, and every group except your label, are picked out by Groq from what the screenshot shows, so check them. Enter your LinkedIn name in Settings so it knows which messages are yours.
- People are matched by name. Two people with the same name are kept apart only when you captured each one's profile page.
- You can change the choices for each group in Settings. They apply to new captures, or to old ones after **Read again**.

## To do

Shows the next step for each person, soonest first, and puts the number due on the Dock icon while LinkLog is open. Steps are worked out from your captures: check a request after 7 days, say hello once accepted, reply if they wrote last, follow up after 7 days without a reply. Click a person to set a meeting date or reminder, tick "We met" and add notes.

**Draft a message** asks Groq for a short message based on your aim in Settings and what you captured about the person. LinkLog never sends anything. Copy it, check it and send it yourself.

## Sectors

Collects what people say is happening in each sector, from captured posts and conversations and from your notes, with who said it and when. **Summarize** asks Groq for a short summary of the newest 40 points, with numbers that point back to each source. These are individual views picked out by AI, so check anything important.

Sectors use the industry choices in Settings. Older captures need **Read again**.

## Privacy

- Nothing is captured until you press the button.
- On LinkedIn, the extension uses only the screenshot, page title and address. On Naukri, it also reads the job description from the page. Job descriptions are not sent to Groq.
- Each screenshot is sent to Groq, including anything private in it, such as messages. Message drafts and sector summaries send Groq the related notes and messages when you press their buttons. Turn this off in LinkLog's Settings to read text on your Mac only.
- Groq says it doesn't keep requests by default but may log them for up to 30 days to investigate errors or abuse. You can opt out in its Data Controls settings. See [its data page](https://console.groq.com/docs/your-data).
- People searches send Serper the company's name and nothing about you beyond your key.
- Your Groq and Serper keys are stored in the Mac's Keychain, not in this repository. The extension never sees them.
- Captures are stored unencrypted in `~/Library/Application Support/LinkLog`.

## LinkedIn's rules

LinkedIn's User Agreement (section 8.2) restricts software, including browser plugins, that scrapes or copies its services. It may treat this tool as covered even though every capture is manual. Read the current terms before relying on it. Captures also hold other people's personal information, so take care when sharing exports.

## Tests

From this folder on a Mac: `swiftc -swift-version 5 Core/*.swift Tests/main.swift -o /tmp/linklog-tests && /tmp/linklog-tests`
