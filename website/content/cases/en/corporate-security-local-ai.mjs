export default {
  slug: 'corporate-security-local-ai',
  category: 'AI & Knowledge Base',
  navTitle: 'NDA & InfoSec',
  seoTitle: 'Local NDA Meeting Transcription Without the Cloud — Pisa',
  seoDescription: 'Record and transcribe NDA calls completely on your Apple Silicon Mac. No meeting bots, App Sandbox isolation, open source on GitHub, and local MCP for your LLM.',
  keywords: [
    'local NDA meeting transcription',
    'offline call transcription for security teams',
    'private meeting recorder Mac',
    'MCP server for corporate LLM',
  ],
  badge: 'AI & Knowledge Base',
  h1: 'NDA meeting transcription your security team can actually approve',
  lead: 'When calls cannot leave your perimeter for a public cloud, standard cloud transcribers and bots are out of the question. Pisa records and transcribes speech completely on your Mac, runs inside the macOS App Sandbox, and connects to a local or corporate LLM over stdio with zero open network ports.',
  cardSummary: 'Audio and models on any Apple Silicon Mac from 8 GB RAM, open source on GitHub, App Sandbox, local search, and corporate or local LLM integration',
  screenshot: {
    src: '/assets/en/settings-mcp.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Export & MCP section. Local MCP server toggle, stdio connection command, and Markdown auto-export folder on your Mac.',
    caption: 'Audio and transcripts stay on your Mac disk, while local MCP access and Markdown auto-export are controlled in Settings',
  },
  secondaryScreenshot: {
    src: '/assets/en/speaker-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Pisa Meeting Voices sheet. Audio clips and transcript lines on the left, speaker labeling and saved voice profile controls on the right.',
    caption: 'Speaker names and voice embeddings stay locally inside the app container and are never passed over MCP',
  },
  problemsTitle: 'Why security teams block standard AI transcribers',
  problems: [
    {
      title: 'Audio and transcripts leave for third-party servers',
      text: 'Most services upload meeting recordings to a vendor cloud and store them there for months. For banking projects, government contracts, and strict NDAs, that directly violates security policy.',
    },
    {
      title: 'Meeting bots violate client call policies',
      text: 'An automated bot joining Zoom or Microsoft Teams is visible to every participant, often waits in the lobby for admission, and may be banned by the client. Negotiations can stall before the agenda even starts.',
    },
    {
      title: 'Closed-source clients cannot be audited',
      text: 'InfoSec cannot inspect a closed binary to verify which endpoints it contacts or what it writes to logs. Without source code, security reviews drag on for months.',
    },
    {
      title: 'Mandatory accounts and background sync',
      text: 'Even utilities that appear local often require a corporate email login and sync meeting metadata to a web dashboard. That is unacceptable in an isolated environment.',
    },
  ],
  workflowTitle: 'How a closed-loop workflow runs from recording to report',
  workflowLead: 'All recording and speech recognition runs on Apple Silicon, while keeping transcript text strictly inside your local or corporate perimeter also depends on your MCP client settings',
  steps: [
    {
      title: 'Models and library stay on your Mac disk',
      text: 'On first launch, Pisa downloads about 5.5 GB of local English and Russian speech models, after which transcription requires no internet connection. On Macs with under 12 GB RAM (including 8 GB models), live transcription during recording and turbo mode are disabled to reduce memory pressure, and transcription starts automatically right after recording stops.',
    },
    {
      title: 'App Sandbox, open source, and local export',
      text: 'The app runs inside the macOS App Sandbox, and the source code for both the Mac app and the MCP server is public on GitHub. For offline minutes, Pisa provides local export via Share → Transcript as PDF… and Markdown export straight to your Mac disk.',
    },
    {
      title: 'Read-only MCP over stdio with zero open ports',
      text: 'The <code>pisa-mcp</code> helper inside Pisa.app opens no HTTP server and grants read-only access. Its responses omit audio files, local disk paths, and voice embeddings, and access can be disabled with a single toggle.',
    },
    {
      title: 'Connected to a local or corporate LLM',
      text: 'Pisa sends transcript text only to the connected local MCP client. To keep text strictly within your security perimeter, verify both your chosen local model or internal gateway and the MCP client\'s model routing, history sync, and logging settings.',
    },
  ],
  aiSection: {
    title: 'What a local or corporate agent does with confidential meetings',
    lead: 'Even without sending audio to external clouds, you get fast archive search and clean meeting minutes. Make sure to verify both your model and auto-export folder as well as your MCP client\'s routing, history sync, and logging behavior.',
    tabs: [
      {
        id: 'security-protocol',
        label: 'In-perimeter minutes',
        prompt: 'Using our corporate model, draft minutes from today\'s Security Committee meeting: approved measures, deadlines, and owners.',
        toolTrace: 'pisa · list_meetings · read_transcript',
        answerIntro: 'Three decisions were recorded during the closed session:',
        bullets: [
          '<strong>Token rotation</strong> — migrate service keys to short-lived certificates by November 15.',
          '<strong>Contractor access</strong> — restrict entry to the corporate VPN with hardware two-factor authentication.',
          '<strong>Follow-up audit</strong> — David and the infrastructure team will deliver the log review report in two weeks.',
        ],
        sources: [
          'Security Committee · David · 14:08',
          'Security Committee · Me · 33:45',
        ],
      },
      {
        id: 'nda-search',
        label: 'NDA search',
        prompt: 'Search the "Contracts" folder for every mention of data residency and termination terms.',
        toolTrace: 'pisa · list_folders → search_transcripts "residency"',
        answerIntro: 'Two key clauses surfaced across the negotiation transcripts:',
        bullets: [
          '<strong>Client requirement</strong> — database backups must stay strictly inside an EU data center with zero cross-border replication.',
          '<strong>Notice period</strong> — legal counsel aligned on 30 calendar days for unilateral termination of the pilot.',
          '<strong>Exact verification</strong> — the <code>pisa://</code> link opens the verbatim wording from both sides before redlining the contract.',
        ],
        sources: [
          'NDA Negotiation · Client Counsel · 19:22',
          'NDA Negotiation · Sarah · 44:10',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'In-perimeter meeting minutes',
        text: 'Read today\'s meeting from the Confidential folder and write concise minutes. Include attendees, decisions made, deadlines, and open risks.',
      },
      {
        label: 'NDA terms check across negotiations',
        text: 'Use search_transcripts in the Negotiations folder to find all mentions of data retention periods and NDA terms. List restrictions on third-party disclosure with pisa:// links.',
      },
      {
        label: 'Monthly meeting access audit',
        text: 'Check all recordings from the past month via list_meetings and find meetings with unlabeled speakers. Help me build a list of older calls ready for archiving.',
      },
    ],
  },
  faq: [
    {
      q: 'When does Pisa ever make network requests?',
      a: 'Internet access is only needed to download local recognition models during initial setup and check for app updates. Pisa also sends anonymized TelemetryDeck usage metrics with zero audio, transcripts, or names, and you can disable telemetry completely in Settings → General.',
    },
    {
      q: 'How does Markdown auto-export affect privacy?',
      a: 'Files are saved to whichever local folder you pick on your Mac. If you choose a folder inside iCloud Drive or Dropbox, those files will sync to that cloud service, so pick a strictly local folder for NDA work.',
    },
    {
      q: 'Why can security teams approve Pisa quickly?',
      a: 'The app runs inside the macOS App Sandbox, requires no user account, and has public source code on GitHub. Its local MCP server opens no network ports and never exposes audio files or voice embeddings.',
    },
    {
      q: 'How do I guarantee transcripts never reach a cloud LLM?',
      a: 'Pisa itself never sends text to an LLM; it only passes transcript text to your connected local MCP client. Keeping text strictly inside your perimeter depends on choosing a local model or internal corporate gateway as well as checking the MCP client\'s routing, history sync, and logging settings.',
    },
  ],
  related: ['ai-assistant-mcp', 'managers-and-1on1', 'it-meetings'],
};
