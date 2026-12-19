export default {
  slug: 'zoom',
  category: 'Call Apps',
  navTitle: 'Zoom Calls',
  seoTitle: 'Record & Transcribe Zoom Calls on Mac Without a Bot — Pisa',
  seoDescription: 'Local Zoom recording and transcription on Mac with no bot or host permissions. Echo-canceled tracks, IT terms, Obsidian Markdown auto-export, and MCP access.',
  keywords: [
    'record Zoom calls on Mac without a bot',
    'local Zoom meeting transcription',
    'record Zoom without host permission',
    'Zoom transcription to Markdown and MCP',
  ],
  badge: 'Call Apps',
  h1: 'Record and transcribe Zoom calls without a bot',
  lead: 'You no longer need to ask a Zoom host for recording permissions or invite a third-party bot into the room. Pisa captures your mic and system audio directly on your Mac, recognizes mixed technical terms, and passes transcripts straight to your AI agent.',
  cardSummary: 'Local Zoom recording without host permissions or bots, separate echo-canceled tracks, and Markdown export',
  screenshot: {
    src: '/assets/en/meeting.png',
    width: 2316,
    height: 1408,
    alt: 'Pisa meeting window showing folders and date-grouped recordings on the left, waveform player and transcript in the center, and talk-time balance on the right.',
    caption: 'A Zoom meeting in Pisa: folders, date-grouped recordings, synced waveform player, and talk-time balance',
  },
  secondaryScreenshot: {
    src: '/assets/en/settings-recording.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Recording section showing macOS microphone and system audio permissions, auto-recording options, and transcription modes.',
    caption: 'Settings → Recording verifies macOS audio permissions and configures local capture without joining Zoom as a bot',
  },
  problemsTitle: 'What goes wrong with built-in Zoom recording and bots',
  problems: [
    {
      title: 'Recording is locked without host privileges',
      text: 'On external calls with clients and partners, the host usually disables local recording. Asking for permission at the start feels awkward, and promised cloud recordings often never arrive.',
    },
    {
      title: 'Bots get stuck in the waiting room',
      text: 'Third-party AI notetakers join Zoom as separate participants and trigger recording banners that put guests on edge. If the host leaves the bot in the lobby, you finish the call with zero notes.',
    },
    {
      title: 'Technical jargon and mixed languages break captions',
      text: 'Engineering and product teams constantly mix English acronyms like Zoom, KPI, API, and PRs into conversation or switch between English and Russian. Default captions turn specialized terms into garbled words.',
    },
    {
      title: 'Recordings disappear into cloud archives',
      text: 'Even when a Zoom cloud recording is saved, digging up one decision a month later takes too long. Generic recaps sit apart from your tasks, emails, and Obsidian notes.',
    },
  ],
  workflowTitle: 'How to record and review Zoom calls in Pisa',
  workflowLead: 'Four steps from starting a Zoom call on your Mac to Markdown notes and AI agent answers',
  steps: [
    {
      title: 'Capture directly from macOS with no bot',
      text: 'Hit record in Pisa while Zoom is running in the desktop app or browser — a Dock badge always shows active recording status. Mic and system audio record on separate tracks with echo cancellation; if you switch to AirPods or another mic mid-call, Pisa reconnects and continues recording (a brief pause may occur during the switch, and if reconnection fails it cleanly stops and saves all audio captured so far).',
    },
    {
      title: 'Terms, Voices, speaker filter, and search',
      text: 'A built-in glossary handles IT terminology, and you only need to label teammates once in Voices. Filter any transcript by speaker, or run cross-meeting search to highlight matches and place clickable markers along the waveform.',
    },
    {
      title: 'Auto-export to Markdown and formatted PDF',
      text: 'Turn on auto-export in Settings → Export & MCP to save Markdown notes straight to a folder like your Obsidian vault, where speaker or term edits update files automatically. For colleagues without Obsidian, export via Share → Transcript as PDF… or save M4A audio.',
    },
    {
      title: 'Work with call outcomes via MCP',
      text: 'Connect Claude Code, Codex, Cursor, BB, or Hermes to the read-only local stdio MCP server inside Pisa.app. Your agent pulls verified decisions, cross-checks them against project files, and cites <code>pisa://</code> audio links.',
    },
  ],
  aiSection: {
    title: 'What an AI agent pulls from your Zoom calls',
    lead: 'Pisa supplies your agent with exact quotes, speaker names, and timestamps over MCP. The agent combines what was said on Zoom with your codebase, briefs, and task list.',
    tabs: [
      {
        id: 'zoom-client',
        label: 'Client call',
        prompt: 'Collect every requirement and constraint from yesterday’s Zoom call with the retail engineering team.',
        toolTrace: 'pisa · search_meetings "retail" → read_transcript',
        answerIntro: 'From the one-hour transcript, the client confirmed three constraints:',
        bullets: [
          '<strong>REST API integration</strong> — the customer prefers not to deploy a message broker yet, so webhooks move to phase two.',
          '<strong>VPN access</strong> — staging access opens Friday once static IPs are approved by security.',
          '<strong>Pilot scope</strong> — agreed on the starter tier for up to 50 seats without custom reporting work.',
        ],
        sources: [
          'Retail Sync · Mark · 15:40',
          'Retail Sync · Me · 38:12',
        ],
      },
      {
        id: 'zoom-followups',
        label: 'Open tasks',
        prompt: 'Check all Zoom calls from this week in the Product folder and list commitments that lack a clear deadline.',
        toolTrace: 'pisa · list_folders → list_meetings → read_transcript',
        answerIntro: 'Three meetings had follow-ups where no target date was stated:',
        bullets: [
          '<strong>Checkout mockups</strong> — Hannah offered to share the updated flow once copy edits are finalized.',
          '<strong>Funnel metrics</strong> — David will investigate the mobile web conversion drop if request logs have enough detail.',
          '<strong>Contract addendum</strong> — Sam is waiting on final redlines from vendor legal.',
        ],
        sources: [
          'Product Sync · Hannah · 22:08',
          'Metrics Review · David · 49:15',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Post-call client follow-up',
        text: 'Use search_meetings to find yesterday’s client call and read the full transcript. Draft a short recap email listing what was confirmed, any risks flagged, and next steps with owners.',
      },
      {
        label: 'Find a specific quote by keyword',
        text: 'Run search_transcripts for "rate limit" and "pricing" over the past month. Return every matching quote with the speaker name, surrounding context, and a pisa:// link.',
      },
      {
        label: 'End-of-day call roundup',
        text: 'Call list_meetings for today’s date and read all finished transcripts. Compile a single list of decisions made, my commitments, and open questions.',
      },
    ],
  },
  faq: [
    {
      q: 'Do I need Zoom host permissions to record a call with Pisa?',
      a: 'No. Pisa stays outside Zoom’s built-in recording controls and never asks the host for access. It captures your microphone and system audio locally on Apple Silicon Macs running macOS 15+ (8 GB+ RAM).',
    },
    {
      q: 'Will there be echo if I join a Zoom call without headphones?',
      a: 'Pisa records your microphone and system audio on separate tracks with echo cancellation enabled. Your lines are tagged separately as Me without duplicating other participants’ voices.',
    },
    {
      q: 'Can other Zoom participants tell that I am recording?',
      a: 'No external bot joins the meeting room and Zoom shows no recording notification. Still, be sure to inform participants when company policy or local law requires consent.',
    },
    {
      q: 'What if someone already sent me a Zoom recording file?',
      a: 'Drag and drop existing M4A, WAV, or MP3 recordings straight into the Pisa window. On-device models (~5.5 GB) transcribe English and Russian files locally just like live calls.',
    },
  ],
  related: ['google-meet', 'kontur-tolk', 'local-vs-cloud-transcription'],
};
