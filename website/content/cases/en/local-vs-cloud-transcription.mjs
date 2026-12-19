export default {
  slug: 'local-vs-cloud-transcription',
  category: 'AI & Knowledge Base',
  navTitle: 'Local vs. Cloud',
  seoTitle: 'Local vs. Cloud Meeting Transcription: Pros & Cons — Pisa',
  seoDescription: 'An honest comparison of local transcription on Mac with Pisa vs. cloud services: privacy, meeting bots, time limits, platforms, and AI agent workflows.',
  keywords: [
    'local vs cloud meeting transcription',
    'offline vs cloud call transcription',
    'record meetings locally on Mac',
    'no bot meeting transcription',
    'cloud meeting bot alternative',
  ],
  badge: 'Approach Comparison',
  h1: 'Local vs. cloud meeting transcription: an honest breakdown',
  lead: 'Cloud services offer convenient shareable web links across any device, while sending recordings to vendor servers and often dropping a bot into the call. Local recording on Mac keeps audio and NDA discussions on your own disk, provided your team runs Apple Silicon.',
  cardSummary: 'Pros, trade-offs, and a side-by-side table comparing cloud bot services with local transcription on Mac',
  screenshot: {
    src: '/assets/en/meeting.png',
    width: 2316,
    height: 1408,
    alt: 'Pisa meeting view in light mode. Folders and call list on the left, synchronized waveform player and transcript in the center, and speech balance on the right.',
    caption: 'The entire recognition engine runs locally on your Mac with zero cloud servers, upload queues, or per-minute billing',
  },
  secondaryScreenshot: {
    src: '/assets/en/settings-recording.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Recording section. macOS microphone and system audio permissions, automatic recording, and live transcription toggles.',
    caption: 'Settings → Recording manages macOS audio permissions, experimental auto-recording, and during-call transcription',
  },
  problemsTitle: 'Where cloud transcription wins and where it gets in the way',
  problems: [
    {
      title: 'Cloud strength: shared web links across every OS',
      text: 'If your team uses Windows, Linux, and smartphones and everyone needs a one-click web player URL, a cloud service handles that smoothly. A native app like Pisa lives on one Mac and hosts no web player.',
    },
    {
      title: 'Local requirement: Apple Silicon Mac, 8 GB+ RAM, and 5.5 GB disk',
      text: 'To recognize English and Russian speech, separate speakers, and re-check tricky passages offline, models run straight on your Mac. Pisa requires Apple Silicon with 8 GB+ RAM, macOS 15 or newer, and roughly 5.5 GB of free space; on Macs with under 12 GB RAM (including 8 GB models), live transcription during recording and turbo mode are disabled to reduce memory pressure, and transcription starts automatically right after recording stops.',
    },
    {
      title: 'Cloud drawback: context leakage and a bot in the room',
      text: 'In a cloud pipeline, audio containing personal data, budget figures, and architecture details goes to external servers while an uninvited bot joins the call. During interviews, customer discovery, and client negotiations, that disrupts conversation and fails security reviews.',
    },
    {
      title: 'Cloud drawback: minute caps and generic summaries',
      text: 'Most web tools charge per seat with monthly hour limits and produce disconnected recaps. They lack access to your codebase, issue tracker, and docs, forcing you to rewrite action items by hand.',
    },
  ],
  comparison: {
    title: 'Local in Pisa vs. cloud: side-by-side comparison',
    lead: 'Key differences that affect security, cost, and daily call workflows',
    columns: ['Criterion', 'Cloud Service', 'Local in Pisa'],
    rows: [
      ['Audio storage', 'Uploaded to vendor servers', 'Stays on your Mac inside App Sandbox'],
      ['Bot in the call', 'Often joins as a visible participant', 'Zero bots; records system audio and microphone directly'],
      ['Supported calls', 'Depends on service plugins and integrations', 'Any call on Mac plus drag-and-drop M4A, WAV, and MP3 files'],
      ['Pricing and limits', 'Per-seat subscription and monthly minute caps', 'Free, no account required, no recording time limits'],
      ['AI post-processing', 'Built-in template summary isolated from your docs', 'Local MCP connecting your AI agent to your tasks and code'],
      ['Offline work and speed', 'Requires internet and file upload waiting', 'Runs offline on Apple Silicon'],
      ['Platforms and memory', 'Browser, Windows, macOS, mobile OSes', 'Apple Silicon Mac with 8 GB+ RAM, macOS 15+; under 12 GB RAM, transcription starts after recording'],
      ['Playback and review', 'Browser web player tied to network speed', 'Synchronized player with interactive waveform: jump by clicking a wave or line'],
      ['Search and analysis', 'Search and filters depend on plan tier', 'Cross-meeting and in-meeting search with highlights (In Context / Matches Only), waveform markers jumping to the exact second, speech balance, and speaker filter'],
      ['Mac interface', 'Browser web portal tied to connectivity', 'Native macOS window with light and dark (Graphite) themes'],
      ['Sharing and export', 'Shared web link and online player for teams', 'Formatted PDF, Markdown / Obsidian files, and M4A audio export'],
    ],
  },
  workflowTitle: 'How to choose the right setup for your team',
  workflowLead: 'The decision depends on whether you prioritize a cross-OS web portal or privacy and tight integration with your own AI agent',
  steps: [
    {
      title: 'Stay on the cloud if you need a web player on Windows and iOS',
      text: 'When a team spans multiple platforms and the primary workflow is dropping a link to play back a recording in a browser, a cloud meeting tracker is more convenient. That is a practical trade-off when calls contain no strict NDAs.',
    },
    {
      title: 'Pick Pisa if you work on Mac and value privacy',
      text: 'When calls cover candidate personal data, commercial terms, or proprietary architecture, keeping audio on your own computer prevents leaks. You also remove call bots and monthly minute caps.',
    },
    {
      title: 'Pair local recording with your preferred LLM over MCP',
      text: 'With Pisa, audio always stays on your Mac while you choose which model handles text analysis. Connect Claude Code or Codex to a cloud LLM for personal work, or route through an internal corporate or local model inside your security perimeter.',
    },
    {
      title: 'Migrate your old archive without losing history',
      text: 'If you previously downloaded recordings from Zoom, a voice recorder, or cloud tools, drag and drop M4A, WAV, and MP3 files into Pisa. Transcripts land in your unified library and optionally export straight to Markdown for Obsidian.',
    },
  ],
  aiSection: {
    title: 'Why your own AI agent over MCP beats cloud summaries',
    lead: 'A cloud recorder only sees a single call transcript and summarizes it with a generic template. Your agent in an IDE or terminal already reads your codebase, specs, and notes, and gains access to every past meeting via Pisa MCP.',
    tabs: [
      {
        id: 'context-diff',
        label: 'Project context',
        prompt: 'Compare yesterday\'s architecture call in Pisa with our API spec in docs/api.yaml: which decisions from the meeting conflict with the current contract?',
        toolTrace: 'pisa · list_meetings · read_transcript → cross-check docs/api.yaml',
        answerIntro: 'The agent immediately flagged three mismatches against the live contract:',
        bullets: [
          '<strong>Pagination format</strong> — the team decided to switch to cursor-based pagination, while <code>docs/api.yaml</code> still defines <code>offset</code>.',
          '<strong>Required response field</strong> — Daniel asked to include <code>request_id</code> for error tracing, which is missing from the schema.',
          '<strong>v1 deprecation date</strong> — everyone agreed to keep the legacy API active until March, postponing sunset past the January release.',
        ],
        sources: ['API Arch Sync · Daniel · 14:22', 'API Arch Sync · Me · 28:05'],
      },
      {
        id: 'cross-meetings',
        label: 'Cross-call patterns',
        prompt: 'Scan all meetings in the "Clients" folder to see which security objections came up most often over the last month.',
        toolTrace: 'pisa · list_folders · list_meetings "Clients" · search_transcripts "security"',
        answerIntro: 'A synthesis across seven client calls that a single-meeting cloud summary would miss:',
        bullets: [
          '<strong>External cloud restrictions</strong> — three fintech prospects paused their pilot until we confirmed full operation inside their perimeter.',
          '<strong>Source audit requests</strong> — two InfoSec teams asked for the public repository link before approving installation on company Macs.',
          '<strong>Questionnaire bottlenecks</strong> — four deals stalled on documenting network ports and microphone access details.',
        ],
        sources: ['FinCore Presales · 18:10', 'Northstar Call · 09:44', 'Vertex Deal Review · 26:30'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Cross-check a call against code and tasks',
        text: 'Read my latest meeting through Pisa MCP and compare the spoken agreements against current files in this repo. List only concrete discrepancies and new action items with pisa:// links.',
      },
      {
        label: 'Spot shifting commitments across weeks',
        text: 'Use search_transcripts to find every discussion about "database migration" over the past month and show how deadlines and owners changed from call to call.',
      },
      {
        label: 'Update your local Obsidian vault',
        text: 'Gather key outcomes from today\'s calls via Pisa MCP and append them to my Obsidian daily note as a task checklist and open questions with timestamps.',
      },
    ],
  },
  faq: [
    {
      q: 'Does local transcription in Pisa match large cloud services in accuracy?',
      a: 'Pisa runs locally on Apple Silicon for both English and Russian speech, re-checks difficult passages with multiple models, and preserves technical terms and custom names through its built-in glossary and Dictionary. For clean mic and system audio, accuracy matches cloud providers, and on noisy lines a pisa:// link jumps straight to the exact second in the synchronized waveform player.',
    },
    {
      q: 'Does data stay completely local if I connect a cloud LLM via MCP?',
      a: 'Audio files, the local database, and voice embeddings never leave your Mac. Pisa sends transcript text to your connected local MCP client, so keeping text strictly within a security perimeter also depends on choosing a local or corporate model and checking the MCP client\'s routing, history sync, and logging settings.',
    },
    {
      q: 'Are there Windows, Linux, or iPhone versions of Pisa?',
      a: 'No, Pisa is built natively for Apple Silicon Macs running macOS 15 or newer. You can still transfer M4A, WAV, or MP3 recordings from a phone, voice recorder, or another computer to your Mac and transcribe them in Pisa.',
    },
    {
      q: 'How much disk space and memory does local transcription use?',
      a: 'Pisa is free and runs on Apple Silicon Macs starting at 8 GB RAM with macOS 15 or newer, including entry-level MacBook Air models. Local speech models take about 5.5 GB on disk and download once during setup. On Macs with under 12 GB RAM (including 8 GB models), live transcription during recording and turbo mode are disabled to reduce memory pressure, and transcription starts automatically right after recording stops.',
    },
  ],
  related: ['corporate-security-local-ai', 'ai-assistant-mcp', 'obsidian-knowledge-base'],
};
