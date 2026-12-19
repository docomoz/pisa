export default {
  slug: 'google-meet',
  category: 'Call Apps',
  navTitle: 'Google Meet Calls',
  seoTitle: 'Record and Transcribe Google Meet on Mac Without Bots — Pisa',
  seoDescription: 'Record Google Meet on Mac in Chrome, Safari, or Arc without extensions or bots. Recognizes speakers by voice, preserves IT terms, and connects to AI agents via MCP.',
  keywords: [
    'record Google Meet on Mac without extensions',
    'local Google Meet transcription',
    'transcribe Chrome Safari Arc calls',
    'record Google Meet without bot',
    'Pisa MCP Google Meet',
  ],
  badge: 'Call Apps',
  h1: 'Record and Transcribe Google Meet on Mac Without Extensions or Bots',
  lead: 'Pisa captures Google Meet calls in Chrome, Safari, and Arc at the macOS system level with no browser plugins or paid Google Workspace tier required. It separates your mic from browser audio, transcribes English and Russian locally on Apple Silicon, and identifies teammates by voice.',
  cardSummary: 'Works in Chrome, Safari, and Arc without extensions or bots, identifies speakers by voice, and connects to AI agents via MCP',
  screenshot: {
    src: '/assets/en/speaker-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Speaker voice labeling in Pisa. Transcript segments on the left with speaker assignment and saved voice samples on the right.',
    caption: 'Voice profiles recognize regular teammates on browser calls where client participant feeds are unavailable',
  },
  secondaryScreenshot: {
    src: '/assets/en/settings-recording.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Recording section. macOS microphone and system audio permissions, auto-record triggers, and transcription modes.',
    caption: 'Local system audio and mic capture works with Google Meet in any browser without plugins or bots',
  },
  problemsTitle: 'Why Built-In Google Meet Recording Falls Short',
  problems: [
    {
      title: 'Native recording is locked to paid Workspace tiers',
      text: 'Free accounts and external guest links hide the record button, and outside hosts rarely enable it for you. Once the tab closes, you are left with zero audio and zero notes.',
    },
    {
      title: 'Browser extensions break and demand broad permissions',
      text: 'Chrome add-ons break after Meet UI updates, skip Safari altogether, or ask to read every open tab. Corporate browser policies frequently block third-party extensions outright.',
    },
    {
      title: 'Meeting bots and cloud uploads create friction',
      text: 'An uninvited recording bot makes candidates and clients uneasy, while NDA rules often prohibit uploading call audio to external servers. Local Mac capture avoids both issues.',
    },
    {
      title: 'Technical jargon and acronyms get mangled',
      text: 'Engineering and product syncs pack in framework names, CORS, rate limiters, and bilingual phrases. Without a domain dictionary, reading raw transcripts takes longer than rewatching.',
    },
  ],
  workflowTitle: 'How to Record Google Meet on Mac With Pisa',
  workflowLead: 'Grant mic and system audio access once on macOS 15+ (Apple Silicon, 8 GB+ RAM) and record from any browser',
  steps: [
    {
      title: 'Join Meet in your preferred browser',
      text: 'Open your Google Meet link in Chrome, Safari, Arc, or Firefox and start recording in Pisa. Your microphone and browser audio record onto separate echo-cancelled tracks; if you switch to AirPods mid-call, Pisa reconnects and continues recording after a brief pause (and if switching fails, it stops cleanly and preserves all recorded audio).',
    },
    {
      title: 'Label voices once for future browser calls',
      text: 'Even without calendar integration, Pisa matches speakers against voice samples saved in Voices and marks your own lines as "Me". Each meeting shows talk-time balance and lets you filter lines by speaker.',
    },
    {
      title: 'Custom glossary and flexible export formats',
      text: 'The built-in technical glossary handles common IT terms, while Dictionary locks in internal service and project names. Export formatted PDFs, sync Markdown straight to Obsidian, or save M4A audio.',
    },
    {
      title: 'Waveform search markers and local stdio MCP',
      text: 'Cross-meeting search highlights keyword hits directly on the audio waveform, and <code>Settings → Export &amp; MCP</code> exposes a read-only local stdio server to Claude Code, Codex, Cursor, or BB. Click any waveform marker or <code>pisa://</code> link to jump straight to that second.',
    },
  ],
  aiSection: {
    title: 'Connect Google Meet Discussions to Your Code and Docs',
    lead: 'Pisa avoids generic disconnected summaries and opens a read-only local MCP bridge for your AI coding agent. Your assistant cross-checks what was said on Meet against repositories, tickets, and specs.',
    tabs: [
      {
        id: 'standup-review',
        label: 'Release Sync',
        prompt: 'From today’s Google Meet release 2.4 sync, list what is blocking deployment, what landed in PRs, and what needs verification before tonight.',
        toolTrace: 'pisa · search_meetings "release 2.4" · read_transcript → 34 min',
        answerIntro: 'Key engineering takeaways from the Meet call:',
        bullets: [
          '<strong>Auth blocker</strong> — Nathan found a refresh-token race condition under VPN routing and targets a fix by 5:00 PM.',
          '<strong>Migration window</strong> — Switching the sessions table moved to Wednesday morning to avoid nightly billing jobs.',
          '<strong>Staging check</strong> — Kate asked to run the load profile on staging before flipping the feature flag.',
        ],
        sources: ['Release 2.4 · Nathan · 09:14', 'Release 2.4 · Kate · 22:38'],
      },
      {
        id: 'cross-sync',
        label: 'Cross-Call Search',
        prompt: 'When did the team last agree on rate limiter thresholds for the public API across November Google Meet calls?',
        toolTrace: 'pisa · search_transcripts "rate limiter" → 5 lines across 2 calls',
        answerIntro: 'Two November sessions recorded exact figures:',
        bullets: [
          '<strong>Default ceiling</strong> — On Nov 6, the team approved 120 requests per minute per token for standard integrations.',
          '<strong>Partner override</strong> — On Nov 14, they agreed to raise partner limits to 600 rpm via config without redeploying.',
          '<strong>Open doc item</strong> — Sam flagged that HTTP 429 retry headers still need to be added to the public docs.',
        ],
        sources: ['API Sync · Nov 6 · Sam · 18:05', 'Partner Track · Nov 14 · Me · 11:42'],
      },
    ],
    promptsTitle: 'Ready-to-Use AI Agent Prompts',
    prompts: [
      {
        label: 'Action list after Meet',
        text: 'Read today’s call from Pisa MCP and list concrete action items: owner, stated deadline, and technical constraints mentioned on the call. Include pisa:// links for each item.',
      },
      {
        label: 'Compare Meet call against spec',
        text: 'Compare yesterday’s architecture discussion in Pisa with the spec file in our repo. Which decisions from the call are missing from the doc or conflict with it?',
      },
      {
        label: 'Recap message for team chat',
        text: 'Using the latest transcript in Pisa, draft a concise recap for Slack or Mattermost: 3 key decisions, open questions, and who needs to reply by tomorrow.',
      },
    ],
  },
  faq: [
    {
      q: 'Do I need a Chrome extension to record Google Meet?',
      a: 'No. Pisa runs as a standalone macOS app on Apple Silicon and records system audio and your mic independently of the browser, working across Chrome, Safari, Arc, Brave, and Firefox.',
    },
    {
      q: 'Will other Google Meet participants see that I am recording?',
      a: 'No bot joins the Google Meet room and no platform recording banner appears because audio is captured locally on your Mac. Let participants know verbally at the start when required by policy or law.',
    },
    {
      q: 'How does Pisa identify speakers in a browser without Meet participant lists?',
      a: 'Pisa compares voices on the system audio track against voice samples you label once in Voices. On future calls, known teammates are recognized automatically.',
    },
    {
      q: 'What if macOS notification sounds chime during a Google Meet call?',
      a: 'Enabling Do Not Disturb on your Mac keeps system alert chimes off the system audio track during important calls. Your own microphone is always recorded separately with echo cancellation.',
    },
  ],
  related: ['zoom', 'it-meetings', 'product-management'],
};
