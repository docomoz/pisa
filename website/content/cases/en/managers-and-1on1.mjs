export default {
  slug: 'managers-and-1on1',
  category: 'Management',
  navTitle: 'Managers & 1-on-1s',
  seoTitle: 'Bot-Free 1-on-1 & Team Sync Recording on Mac — Pisa',
  seoDescription: 'Private on-device recording for team syncs and 1-on-1s on Mac with zero call bots. Learns teammates by voice and helps review daily commitments via MCP.',
  keywords: [
    'record 1-on-1 meetings without bot',
    'local team sync transcription Mac',
    'daily meeting commitments AI recap',
    'private call recording for managers',
  ],
  badge: 'Management',
  h1: 'Private recording for team syncs and 1-on-1s',
  lead: 'In sensitive conversations about burnout, compensation, or hiring, an uninvited cloud bot makes people hold back. Pisa runs locally on your Mac, recognizes teammates by voice, tracks talk-time balance, and helps you review every commitment at the end of the day via your AI agent.',
  cardSummary: 'Bot-free private recording, talk-time balance, speaker filtering, voice recognition, and daily commitment tracking',
  screenshot: {
    src: '/assets/en/speaker-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Meeting Voices sheet in Pisa. Audio clips on the left, speaker name field and Remember voice option on the right.',
    caption: 'Label a teammate once after a call so Pisa recognizes their voice automatically on future meetings',
  },
  secondaryScreenshot: {
    src: '/assets/en/meeting.png',
    width: 2316,
    height: 1408,
    alt: 'Pisa meeting window. Folders and date-grouped recordings on the left, synchronized waveform player and transcript in the center, and talk-time balance on the right.',
    caption: 'Folders keep team syncs and 1-on-1s organized while talk-time balance and speaker filtering surface who said what',
  },
  problemsTitle: 'Why managers lose track of commitments after six back-to-back calls',
  problems: [
    {
      title: 'Cloud bots make 1-on-1s guarded',
      text: 'Nobody wants to talk openly about burnout, team friction, or a role change with a third-party bot sitting in the call and emailing summaries afterward. Sensitive conversations usually go unrecorded altogether.',
    },
    {
      title: 'Small personal promises slip by evening',
      text: 'After six team syncs and two 1-on-1s, assigned tickets live in your tracker while informal favors vanish from memory. A week later, a direct report asks about the compensation review or access request you forgot.',
    },
    {
      title: 'Topics drift from week to week',
      text: 'In recurring meetings with tech leads, it is easy to lose track of where an issue started a month ago. Without a searchable record of past 1-on-1s, spotting progress or recurring friction takes guesswork.',
    },
    {
      title: 'Anonymous "Speaker 1" lines slow down reviews',
      text: 'When a transcript reads "Speaker 1" and "Speaker 2", parsing it takes almost as long as replaying the audio. In a crowded team sync, separating proposals from pushback becomes tedious.',
    },
  ],
  workflowTitle: 'How to run team meetings without losing trust or details',
  workflowLead: 'Local recording on Mac, voice labeling for direct reports, and a fast end-of-day check on commitments',
  steps: [
    {
      title: 'Record silently with zero cloud upload',
      text: 'Start recording directly on your Mac in any call app or browser. Audio stays on your disk and never leaves your computer.',
    },
    {
      title: 'Drag-and-drop folders, Trash, and talk-time balance',
      text: 'Meetings group automatically by date, and you can sort team syncs and 1-on-1s into folders or Trash via drag-and-drop. Label a direct report once in Voices to auto-assign their name later, inspect talk-time balance, and filter lines by speaker.',
    },
    {
      title: 'Markdown notes, PDF export, and highlighted search',
      text: 'Enable Markdown auto-export for your personal vault or share a formatted PDF. Cross-meeting search highlights matches and jumps straight to the exact second in the synchronized waveform player.',
    },
    {
      title: 'End-of-day recap via AI agent',
      text: 'At the end of the day, ask your MCP-connected AI agent to read today’s meetings. Within seconds, you get a clean list of your personal promises, teammate blockers, and unresolved items.',
    },
  ],
  aiSection: {
    title: 'How an AI agent helps managers wrap up the day',
    lead: 'Connect a local, enterprise, or cloud model to Pisa via MCP so you can audit the day without rereading every transcript. For highly sensitive 1-on-1s, run everything strictly with a local model on your Mac.',
    tabs: [
      {
        id: 'evening-promises',
        label: 'Evening recap',
        prompt: 'Review all of today’s meetings: what did I commit to doing myself, and which questions are still open?',
        toolTrace: 'pisa · list_meetings Oct 14 → 5 meetings · read_transcript',
        answerIntro: 'Across five calls today, you made three personal commitments and left two items open:',
        bullets: [
          '<strong>By tomorrow 12:00 PM</strong> — confirm the senior backend salary band with HR for Daniel.',
          '<strong>By Friday</strong> — send the CFO our cost-savings estimate for moving staging off the legacy cluster.',
          '<strong>Unresolved item</strong> — holiday on-call coverage; the team sync ended without locking in the final rotation.',
        ],
        sources: [
          '1-on-1 with Daniel · Me · 16:10',
          'Engineering Sync · Alex · 42:05',
        ],
      },
      {
        id: 'prep-1on1',
        label: 'Before a 1-on-1',
        prompt: 'What did Sarah and I discuss in our last two 1-on-1s, and which follow-ups should I check on?',
        toolTrace: 'pisa · list_meetings speaker: Sarah → 2 meetings · read_transcript',
        answerIntro: 'Three topics from your recent 1-on-1s are worth revisiting today:',
        bullets: [
          '<strong>Delegating routine reports</strong> — Sarah planned to hand off weekly status reports to the intern starting this month.',
          '<strong>Meetup talk</strong> — you promised feedback on her slide outline, which she shared last Wednesday.',
          '<strong>Sprint load</strong> — two weeks ago Sarah flagged that urgent bug fixes were crowding out tech-debt work.',
        ],
        sources: [
          '1-on-1 with Sarah · 2 weeks ago · Sarah · 11:30',
          '1-on-1 with Sarah · last week · Me · 28:44',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'What I promised today',
        text: 'Read every meeting from today and list only the action items I personally committed to. Include who I promised each item to and the agreed deadline.',
      },
      {
        label: '1-on-1 prep agenda',
        text: 'Find the last three meetings with Alex and compile a list of open questions and commitments. Highlight topics he brought up more than once.',
      },
      {
        label: 'Weekly leadership digest',
        text: 'Review this week’s team syncs in the Engineering folder and write a brief status summary covering risks and dates. Add pisa:// links for any contested decisions.',
      },
    ],
  },
  faq: [
    {
      q: 'Can call participants tell that I am running Pisa?',
      a: 'No. Pisa never joins a call as a bot or extra participant; it captures your microphone and system audio locally on your Mac.',
    },
    {
      q: 'Do 1-on-1 recordings leave my Mac for external servers?',
      a: 'Audio files and speech models run 100% locally on your Apple Silicon Mac (8 GB+ RAM, macOS 15+). When using MCP, Pisa passes transcript text to your local MCP client, so keeping text strictly local also depends on your chosen model, routing, history sync, and client logging settings.',
    },
    {
      q: 'How does Pisa tell my voice apart from my teammates’ voices?',
      a: 'Your microphone and system audio record onto separate tracks, so your lines are labeled Me automatically. Label a colleague once in Voices to auto-assign their name on future calls, check talk-time balance, and filter lines by speaker.',
    },
    {
      q: 'Can I block my AI agent from reading private 1-on-1s?',
      a: 'Yes. You can toggle MCP access off anytime in Settings -> Export & MCP, and while it is off no client can read a single transcript. You can also delete sensitive meetings to Trash so MCP tools skip them.',
    },
  ],
  related: ['corporate-security-local-ai', 'product-management', 'obsidian-knowledge-base'],
};
