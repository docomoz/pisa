export default {
  slug: 'telegram-calls',
  category: 'Call Apps',
  navTitle: 'Telegram Calls',
  seoTitle: 'Record and Transcribe Telegram Calls on Mac — Pisa',
  seoDescription: 'Record 1-on-1 and group Telegram calls on Mac with no time limits, plus M4A and MP3 import. Voice labeling, client dictionary, Obsidian export, and MCP search.',
  keywords: [
    'record Telegram calls on Mac',
    'transcribe Telegram voice calls',
    'group Telegram call transcription',
    'import Telegram M4A MP3 recordings',
    'save Telegram calls to Obsidian MCP',
  ],
  badge: 'Call Apps',
  h1: 'Transcribe 1-on-1 and Group Telegram Calls Locally on Mac',
  lead: 'Half of your quick syncs with clients, contractors, and teammates happen in Telegram, where built-in recording is awkward and voice history is impossible to search. Pisa records calls locally on Apple Silicon Macs with no minute caps, imports M4A, WAV, and MP3 files, and exports clean notes to Obsidian or AI agents via MCP.',
  cardSummary: 'Unlimited local recording for 1-on-1 and group Telegram calls, client glossary, Obsidian auto-export, and read-only MCP search',
  screenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting search across library and inside a transcript in Pisa. Folders and snippet matches on the left, highlighted keywords in the center.',
    caption: 'Library-wide search surfaces exact agreements buried across quick Telegram calls',
  },
  secondaryScreenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Terminology review and dictionary editing in Pisa. Extracted words on the left, matching lines and custom spelling field on the right.',
    caption: 'Dictionary locks in client, brand, and project names spoken during 1-on-1 and group Telegram calls',
  },
  problemsTitle: 'Why Work Agreements in Telegram Get Lost',
  problems: [
    {
      title: 'Verbal promises vanish between chat threads',
      text: 'A fifteen-minute Telegram call often replaces a long thread: scope changes, quotes, and revised dates get settled aloud. Two days later, the chat shows nothing and everyone remembers different terms.',
    },
    {
      title: '1-on-1 calls have no simple record button',
      text: 'Recording a spontaneous one-on-one audio or video call in Telegram Desktop takes extra screen capture or virtual audio cables. Nobody wires up virtual mixers for a quick ten-minute check-in.',
    },
    {
      title: 'Saved voice chats pile up unsearchable',
      text: 'Recorded group voice chats, interviews, and voice notes sit in Downloads as raw M4A or MP3 files. Finding one quote or price figure inside hours of audio takes ages.',
    },
    {
      title: 'Client and project names get misheard',
      text: 'Contractors and customers naturally abbreviate company names, modules, and product titles. Standard speech-to-text tools turn them into lookalike words you have to fix by hand.',
    },
  ],
  workflowTitle: 'How to Organize Telegram Calls Into Searchable Notes',
  workflowLead: 'Pisa turns scattered Telegram calls into a structured local archive on Apple Silicon Macs (8 GB+ RAM, macOS 15+) with speaker names and instant search',
  steps: [
    {
      title: 'Record 1-on-1 and group calls in one click',
      text: 'Answer your call in Telegram Desktop and start recording in Pisa with zero minute caps. If you switch to AirPods or another mic mid-call, Pisa reconnects and continues recording after a brief pause (and if switching fails, it stops cleanly and preserves all recorded audio); existing M4A, WAV, and MP3 files can also be dragged straight into your library.',
    },
    {
      title: 'Voice labeling, speaker filters, and client glossary',
      text: 'Label a teammate, client, or contractor once so future Telegram calls auto-tag speakers, show talk-time balance, and filter by participant. Add their company and product names to Dictionary.',
    },
    {
      title: 'Copy to chat, export PDF, or auto-sync Obsidian',
      text: 'Copy clean transcripts in one click back into Telegram, export a formatted PDF for a client recap, or save M4A audio. Enable Markdown auto-export to Obsidian so voice and term fixes update your note automatically.',
    },
    {
      title: 'Verify promises and deadlines through local MCP',
      text: 'Enable the read-only local stdio server in <code>Settings → Export &amp; MCP</code> for Claude Code, Codex, or Cursor and query your entire call history. Every <code>pisa://</code> link opens the synced waveform player at that exact second.',
    },
  ],
  aiSection: {
    title: 'Search Past Telegram Calls and Draft Follow-Ups',
    lead: 'When even quick Telegram check-ins are transcribed locally (~5.5 GB of English and Russian models) and indexed for MCP, verbal commitments stop slipping. Your AI agent finds lines by topic, speaker, or date and drafts clean recaps.',
    tabs: [
      {
        id: 'client-promises',
        label: 'Deals & Deadlines',
        prompt: 'What did we promise Northstar Labs on our last Telegram call, and what estimate edits did they ask for?',
        toolTrace: 'pisa · search_meetings "Northstar Labs" · read_transcript → 18 min',
        answerIntro: 'Yesterday’s transcript captures three concrete commitments:',
        bullets: [
          '<strong>Quote revision</strong> — Send an updated proposal without the analytics add-on by tomorrow to fit their pilot budget.',
          '<strong>Sandbox CRM keys</strong> — The client will share test API credentials right after NDA countersignature.',
          '<strong>Next check-in</strong> — Follow-up call set for Friday at 11:00 AM with their tech lead joining.',
        ],
        sources: ['Northstar Labs Call · Me · 06:24', 'Northstar Labs Call · Roman · 14:52'],
      },
      {
        id: 'contractor-sync',
        label: 'Contractor Syncs',
        prompt: 'Check all November Telegram calls with Marcus to confirm the landing page price and delivery timeline we agreed on.',
        toolTrace: 'pisa · search_transcripts "landing page" · speaker: Marcus → 6 lines',
        answerIntro: 'Here is the timeline agreed across two calls with Marcus:',
        bullets: [
          '<strong>Base scope</strong> — On Nov 5, Marcus estimated five business days for layout and animations once copy is final.',
          '<strong>Added calculator block</strong> — On Nov 11, an interactive pricing widget added 15% to the quote and moved delivery to Monday.',
          '<strong>Acceptance check</strong> — Verify mobile Safari load speed before pointing the production domain.',
        ],
        sources: ['Call with Marcus · Nov 5 · 04:18', 'Landing Page Edits · Nov 11 · 11:03'],
      },
    ],
    promptsTitle: 'Ready-to-Use AI Agent Prompts',
    prompts: [
      {
        label: 'Quick Telegram recap message',
        text: 'Read the latest call via Pisa MCP and write a short recap message to paste back into Telegram: decisions, owners, and deadlines in up to 5 bullets.',
      },
      {
        label: 'Client commitment audit',
        text: 'Find all calls in Pisa involving this client over the past month. List every promised deadline, price figure, and requested change with pisa:// links to key moments.',
      },
      {
        label: 'Update Obsidian project note',
        text: 'Review recent calls in the "Contractors" folder via Pisa MCP and update the project note in Obsidian with task statuses, new constraints, and open questions.',
      },
    ],
  },
  faq: [
    {
      q: 'Does Pisa record both 1-on-1 Telegram calls and group voice chats?',
      a: 'Yes. Pisa captures your mic and macOS system audio, so it works identically for private 1-on-1 calls and group voice chats in Telegram Desktop with no duration limits.',
    },
    {
      q: 'Can I transcribe an audio file already saved from Telegram?',
      a: 'Yes. Drag any M4A, WAV, or MP3 file into the Pisa window to transcribe it locally on your Mac, separate speakers, and add it to your searchable library and MCP index.',
    },
    {
      q: 'How do I teach Pisa client names and project titles?',
      a: 'Open term review inside any finished call, fix a spelling across the whole transcript, and save it to Dictionary. Future Telegram calls automatically apply those spellings.',
    },
    {
      q: 'Do Telegram participants see a bot or recording indicator from Pisa?',
      a: 'No. Pisa runs locally on your Mac without adding a bot to the call. When required by company policy or local law, let participants know at the start of the conversation.',
    },
  ],
  related: ['sales-and-account-management', 'custdev-and-interviews', 'obsidian-knowledge-base'],
};
