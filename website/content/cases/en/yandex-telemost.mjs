export default {
  slug: 'yandex-telemost',
  category: 'Call Apps',
  navTitle: 'Yandex Telemost Calls',
  seoTitle: 'Record and Transcribe Yandex Telemost on Mac — Pisa',
  seoDescription: 'Local Yandex Telemost recording on Mac without browser plugins or bots. Bilingual Russian-English transcription, Obsidian auto-export, and pisa:// deep links for AI.',
  keywords: [
    'Yandex Telemost meeting transcription',
    'record Yandex Telemost on Mac',
    'transcribe Telemost to Obsidian',
    'record browser calls without extensions',
  ],
  badge: 'Call Apps',
  h1: 'Transcribe Yandex Telemost Meetings on Mac',
  lead: 'Most Yandex Telemost calls open directly inside a browser tab where third-party extensions and meeting bots add clutter. Pisa runs locally on Apple Silicon Macs, handles bilingual English and Russian speech alongside IT terminology, and syncs clean notes straight into Obsidian.',
  cardSummary: 'No browser extensions or room bots, accurate bilingual English and Russian IT transcription, Obsidian auto-export, and pisa:// deep links',
  screenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Terminology review in Pisa. Extracted words on the left, matching transcript lines and spelling correction field on the right.',
    caption: 'Rare surnames, brands, and project names are corrected across the whole transcript and saved to Dictionary',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting search in Pisa. Folders and matching recordings with snippets on the left, highlighted transcript matches in the center.',
    caption: 'Library-wide and in-meeting search locates any Yandex Telemost quote with waveform markers in seconds',
  },
  problemsTitle: 'Why Yandex Telemost Notes Slip Through the Cracks',
  problems: [
    {
      title: 'Browser extensions break or pick up tab clutter',
      text: 'Tab-recording plugins often stop working after browser updates or capture audio from unrelated tabs. When teammates switch to the Telemost desktop app, browser extensions stop working altogether.',
    },
    {
      title: 'Bilingual calls and IT jargon get mangled',
      text: 'Distributed product syncs jump between English and Russian while mixing terms like feature flags, KPIs, and merge requests. Weak speech engines mangle technical words and force manual guessing.',
    },
    {
      title: 'Names and internal project titles drift',
      text: 'Without a custom glossary, client names, microservice titles, and product codenames get spelled differently in every call. Searching the archive months later becomes unreliable.',
    },
    {
      title: 'Action items never reach your knowledge base',
      text: 'Even a decent transcript takes time to clean up, timestamp, and copy into Obsidian. After five back-to-back calls, nobody wants to format raw text by hand.',
    },
  ],
  workflowTitle: 'How to Connect Yandex Telemost, Obsidian, and AI Agents',
  workflowLead: 'Two-minute setup works identically for browser tabs and the desktop app on Apple Silicon Macs (8 GB+ RAM, macOS 15+)',
  steps: [
    {
      title: 'Record any Telemost tab or desktop window',
      text: 'Start recording in Pisa before your Yandex Telemost call with zero bots or browser plugins. Mic and system audio record on separate echo-cancelled tracks; if you switch to AirPods mid-call, Pisa reconnects and continues recording after a brief pause (and if a switch fails, it stops cleanly and preserves all recorded audio).',
    },
    {
      title: 'Voice labeling, speaker filters, and terminology glossary',
      text: 'Label teammates once in Voices so future Telemost calls auto-fill their names and unlock per-speaker filtering. Fix tricky surnames or product names once in term review to save them in Dictionary.',
    },
    {
      title: 'Date grouping, Obsidian sync, and formatted PDF',
      text: 'Meetings group cleanly by date, Markdown auto-exports straight into Obsidian, and colleagues outside your vault can receive a formatted PDF or M4A audio export. Edits inside Pisa automatically update the Markdown file.',
    },
    {
      title: 'Waveform search markers and <code>pisa://</code> deep links',
      text: 'Search hits appear directly on the synced audio waveform, and Graphite dark mode makes evening review easy on the eyes. Connect Claude Code, Codex, Cursor, or BB via <code>Settings → Export &amp; MCP</code> to generate summaries with exact <code>pisa://</code> timestamp links.',
    },
  ],
  aiSection: {
    title: 'What an AI Agent Can Do With Telemost Transcripts',
    lead: 'Your assistant reads only the relevant meetings through five read-only MCP tools over local stdio. It pulls speaker-specific takeaways, compares dates, and ties decisions directly to your Markdown vault.',
    tabs: [
      {
        id: 'telemost-summary',
        label: 'Sync Recap',
        prompt: 'Summarize this morning’s Telemost design-system sync and update the project note in Obsidian.',
        toolTrace: 'pisa · list_meetings · read_transcript',
        answerIntro: 'Three decisions from the transcript were added to the note:',
        bullets: [
          '<strong>Table typography</strong> — Claire will switch numeric columns to tabular monospace figures by Wednesday.',
          '<strong>Dark mode contrast</strong> — Daniel will verify Settings and Search contrast tokens before the next release cut.',
          '<strong>Exact reference</strong> — The card padding decision links straight to minute 24 via <code>pisa://</code>.',
        ],
        sources: [
          'Design System Sync · Claire · 12:18',
          'Design System Sync · Daniel · 24:05',
        ],
      },
      {
        id: 'telemost-quotes',
        label: 'Topic Search',
        prompt: 'Search the "Growth" folder for all October calls mentioning landing page redesign or CTA conversion.',
        toolTrace: 'pisa · list_folders → search_transcripts "landing page"',
        answerIntro: 'Library search surfaced two key discussions from October:',
        bullets: [
          '<strong>Download CTA placement</strong> — Hannah asked to move the Mac installer button above the fold on 13-inch laptops.',
          '<strong>Case study copy</strong> — The team agreed to drop generic taglines and highlight real AI agent workflows.',
          '<strong>Audio verification</strong> — Each bullet keeps a <code>pisa://</code> link to replay tone and context.',
        ],
        sources: [
          'Website Redesign · Hannah · 09:41',
          'Copy Review · Me · 33:14',
        ],
      },
    ],
    promptsTitle: 'Ready-to-Use AI Agent Prompts',
    prompts: [
      {
        label: 'Structured Obsidian note',
        text: 'Read today’s meeting via read_transcript and write a structured Markdown summary: key takeaways, decisions, action items, and pisa:// links for primary quotes.',
      },
      {
        label: 'Track one teammate’s feedback',
        text: 'Use search_transcripts filtered by speaker Alex over the last two weeks and collect every comment on architecture and delivery dates.',
      },
      {
        label: 'Weekly folder digest',
        text: 'Check all meetings in the Team folder this week using list_folders and list_meetings, then compile a single list of unresolved questions.',
      },
    ],
  },
  faq: [
    {
      q: 'Do I need a browser extension to record Yandex Telemost?',
      a: 'No. Pisa captures audio at the macOS level and needs no extensions for Chrome, Safari, or Arc. It records both browser tabs and the standalone Yandex Telemost desktop app.',
    },
    {
      q: 'How does Pisa handle English and Russian speech with IT terms?',
      a: 'After downloading ~5.5 GB of local models for Apple Silicon Macs, Pisa transcribes English and Russian on-device, cross-checks tricky segments, and uses a built-in IT glossary plus your custom Dictionary.',
    },
    {
      q: 'Do speaker and term edits sync to Obsidian automatically?',
      a: 'Yes. With Markdown auto-export enabled, renaming speakers or correcting terminology in Pisa automatically updates the exported Obsidian file without manual re-exporting.',
    },
    {
      q: 'What happens when I click a pisa:// link from an AI reply?',
      a: 'Clicking a pisa:// link opens that exact call in Pisa, highlights the matched segment, and starts audio playback at that timestamp. If a re-transcription shifted line boundaries, Pisa jumps to the closest matching time.',
    },
  ],
  related: ['kontur-tolk', 'zoom', 'obsidian-knowledge-base'],
};
