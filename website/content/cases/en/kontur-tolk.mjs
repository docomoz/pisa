export default {
  slug: 'kontur-tolk',
  category: 'Call Apps',
  navTitle: 'Kontur.Talk Calls',
  seoTitle: 'Local Kontur.Talk Recording and Transcription on Mac — Pisa',
  seoDescription: 'Transcribe Kontur.Talk desktop and browser calls locally on Apple Silicon Mac. Built for strict NDA and InfoSec with custom terms, voice IDs, and local stdio MCP.',
  keywords: [
    'Kontur Talk call transcription',
    'record Kontur Talk on Mac locally',
    'offline Kontur Talk transcription',
    'Kontur Talk NDA InfoSec recording',
  ],
  badge: 'Call Apps',
  h1: 'Local Transcription for Kontur.Talk Calls on Mac',
  lead: 'Corporate syncs in Kontur.Talk often happen under strict NDA rules where recordings cannot leave your machine for public cloud services. Pisa captures calls from both the desktop app and browser directly on your Apple Silicon Mac, recognizes teammates by voice, and connects to a local or internal LLM over read-only stdio MCP.',
  cardSummary: 'Local recording for Kontur.Talk desktop and browser calls on Mac, talk-time balance, speaker filtering, company glossary, and local stdio MCP',
  screenshot: {
    src: '/assets/en/speaker-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Speaker labeling view in Pisa. Transcript segments appear on the left while speaker assignment and saved voice samples sit on the right.',
    caption: 'Voice labeling recognizes teammates even when they join a Kontur.Talk call from a guest browser tab',
  },
  secondaryScreenshot: {
    src: '/assets/en/settings-recording.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Recording tab. macOS microphone and system audio permissions, automatic recording triggers, and transcription modes.',
    caption: 'Pisa captures microphone and system audio natively on macOS for both the Kontur.Talk desktop app and browser tabs',
  },
  problemsTitle: 'Why Reviewing Enterprise Calls Is Hard Under InfoSec Rules',
  problems: [
    {
      title: 'Third-party cloud transcribers violate InfoSec policies',
      text: 'Security rules in banking, enterprise, and NDA-covered teams prohibit uploading internal meetings to external servers. Teams end up writing manual minutes or losing key technical details.',
    },
    {
      title: 'Browser participants lose speaker names',
      text: 'Distributed teammates and contractors often join Kontur.Talk links with guest labels or from shared conference rooms. Without voice recognition, the transcript turns into an anonymous wall of text.',
    },
    {
      title: 'Internal jargon and mixed English-Russian terms break',
      text: 'Cross-border engineering calls mix internal platform names, KPI, SLA, and bilingual phrasing like VPN or SDK suffixes. Generic speech tools mangle them and distort final decisions.',
    },
    {
      title: 'Audio and hidden network calls fail security reviews',
      text: 'Even when text analysis stays internal, many recorders rely on closed binaries and external APIs. Security teams block those tools from corporate laptops before rollout.',
    },
  ],
  workflowTitle: 'How to Run a Closed-Loop Kontur.Talk Workflow on Mac',
  workflowLead: 'Recording and transcription run on Apple Silicon (8 GB+ RAM, macOS 15+), while MCP routing depends on your AI client configuration',
  steps: [
    {
      title: 'Capture both the Kontur.Talk app and browser calls',
      text: 'Pisa records system audio and your microphone at the macOS level without browser extensions or room bots, covering both the Kontur.Talk desktop client and web calls. If you switch to AirPods or another mic mid-call, Pisa reconnects and continues recording after a brief pause (and if a switch fails, it stops cleanly and preserves all recorded audio); the Dock icon displays live status.',
    },
    {
      title: 'Company glossary, voice profiles, and talk-time balance',
      text: 'Add internal projects, surnames, and acronyms to Dictionary, and label teammates in Voices to see talk-time balance and filter lines by speaker. Voice embeddings stay inside the macOS App Sandbox and never leave even through MCP.',
    },
    {
      title: 'Local archive, formatted PDF, and M4A export',
      text: 'Organize calls into project folders, keep local Markdown notes, export M4A audio, or share a formatted PDF summary for internal minutes. For NDA meetings, choose a local folder outside iCloud or synced drives.',
    },
    {
      title: 'Archive search and read-only stdio MCP for internal LLMs',
      text: 'Cross-meeting search highlights matches and jumps straight to the exact timestamp on the waveform player. Enable the local read-only stdio server in <code>Settings → Export &amp; MCP</code> without opening network ports so your internal or local LLM can query transcripts safely.',
    },
  ],
  aiSection: {
    title: 'Analyzing Kontur.Talk Meetings Without Cloud Uploads',
    lead: 'Once ~5.5 GB of English and Russian models are downloaded, Pisa runs offline with open-source code your InfoSec team can audit. Paired with an internal or local LLM over stdio MCP, you can draft minutes and verify risks inside your perimeter.',
    tabs: [
      {
        id: 'tolk-protocol',
        label: 'Meeting Minutes',
        prompt: 'Write a concise summary of today’s sync in the "Core Platform" folder: decisions, deadlines, and blocking risks.',
        toolTrace: 'pisa · list_folders → list_meetings → read_transcript',
        answerIntro: 'The team transcript captures three confirmed action items:',
        bullets: [
          '<strong>Staging access</strong> — Infra opens the load-testing environment on Tuesday once the Service Desk ticket clears.',
          '<strong>Security sign-off</strong> — Andrew will send the gateway architecture diagram and port list for InfoSec review by Thursday.',
          '<strong>Release shift</strong> — The rollout moved back by one sprint until key rotation verification passes.',
        ],
        sources: [
          'Platform Sync · Andrew · 11:24',
          'Platform Sync · Me · 29:50',
        ],
      },
      {
        id: 'tolk-search',
        label: 'Decision History',
        prompt: 'Find every mention of "gateway" across last month’s calls with Elena and summarize what the distributed team agreed on.',
        toolTrace: 'pisa · search_transcripts "gateway" speaker: Elena → 4 lines',
        answerIntro: 'Across four quotes from two Kontur.Talk sessions, the agreement is clear:',
        bullets: [
          '<strong>Failover route</strong> — Elena pushed to finish active-active payment gateway redundancy before peak traffic season.',
          '<strong>Timeout ceiling</strong> — Response wait thresholds increased to 5 seconds to cut false disconnects across regions.',
          '<strong>Audio verification</strong> — Follow the <code>pisa://</code> link to replay the exact phrasing before circulating the report.',
        ],
        sources: [
          'Payments Architecture · Elena · 17:02',
          'Ops Review · Elena · 41:36',
        ],
      },
    ],
    promptsTitle: 'Ready-to-Use AI Agent Prompts',
    prompts: [
      {
        label: 'Internal status minutes',
        text: 'Read today’s Kontur.Talk transcript via read_transcript and format brief minutes: attendees, confirmed decisions, owners with due dates, and open questions.',
      },
      {
        label: 'Project timeline changes',
        text: 'Run search_meetings for this project over the past month and list every schedule change. Attach exact quotes and pisa:// links for each item.',
      },
      {
        label: 'Vendor and security risk check',
        text: 'Use search_transcripts to find every mention of "vendor" this quarter and extract raised constraints alongside surrounding context lines.',
      },
    ],
  },
  faq: [
    {
      q: 'Does Pisa work with both the Kontur.Talk desktop app and browser calls?',
      a: 'Yes. Pisa captures system audio and your microphone at the macOS level, so it records both the Kontur.Talk desktop client and calls inside Chrome or Safari. If you switch to AirPods or another mic mid-call, Pisa reconnects and continues recording after a brief pause; if switching fails, it stops cleanly and saves all captured audio.',
    },
    {
      q: 'Do voice samples and transcripts stay on my Mac?',
      a: 'Audio recordings, voice embeddings, and transcripts stay locally on your Mac inside the App Sandbox. Network access is used only to download the ~5.5 GB local models, check for app updates, and send optional anonymous TelemetryDeck counts with zero audio, text, or names (which you can disable in Settings).',
    },
    {
      q: 'Can our InfoSec team audit Pisa before approving it?',
      a: 'Yes. The source code for Pisa and its local MCP server is open on GitHub. In addition, the MCP server in Settings → Export & MCP runs over read-only local stdio with no listening network port and never exposes audio or voice embeddings.',
    },
    {
      q: 'How do we prevent transcript leaks when using an AI assistant?',
      a: 'Pisa shares text only with the local MCP client you connect. To keep all data inside your perimeter, configure that client to use a local or approved corporate model and verify its logging and history-sync settings.',
    },
  ],
  related: ['corporate-security-local-ai', 'yandex-telemost', 'local-vs-cloud-transcription'],
};
