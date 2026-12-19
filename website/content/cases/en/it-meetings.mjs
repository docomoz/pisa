export default {
  slug: 'it-meetings',
  category: 'Engineering & IT',
  navTitle: 'Engineering & Standups',
  seoTitle: 'Daily Standups, Code Reviews & Engineering Syncs on Mac — Pisa',
  seoDescription: 'Local Mac recording for standups, sprint planning, and postmortems. Preserves Kubernetes, API, SLA, and MR terms, identifies speakers, and connects via MCP.',
  keywords: [
    'engineering meeting transcription Mac',
    'record daily standups and code reviews',
    'local IT terminology speech recognition',
    'MCP server for Claude Code and Cursor',
  ],
  badge: 'Engineering & IT',
  h1: 'Transcription for standups, code reviews, and architecture syncs',
  lead: 'Pisa records engineering calls locally on your Mac with zero call bots and preserves Kubernetes, API, SLA, and internal service names. Connect your meeting library to Claude Code, Cursor, or Codex via MCP to verify spoken decisions right against your repository.',
  cardSummary: 'Accurate technical terms, a custom team dictionary, and MCP verification against your codebase',
  screenshot: {
    src: '/assets/en/meeting-dark.png',
    dark: true,
    theme: 'dark',
    width: 2316,
    height: 1408,
    alt: 'Pisa meeting window in Graphite dark theme. Folders and date-grouped meetings on the left, synchronized waveform player and transcript in the center, and speaker talk-time balance on the right.',
    caption: 'Graphite dark theme: folders, date-grouped meetings, synchronized waveform player, and speaker talk-time balance',
  },
  secondaryScreenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Term Review sheet in Pisa. Candidate terms from the transcript on the left, matching lines and an editor to fix spelling and save to your dictionary on the right.',
    caption: 'Term Review fixes acronyms and internal service names across the entire transcript in one pass and saves them to your dictionary',
  },
  problemsTitle: 'Why generic transcribers break on engineering calls',
  problems: [
    {
      title: 'Technical terms and acronyms get mangled',
      text: 'Generic speech models misspell ClickHouse, SLA, table names, and service identifiers into unrelated words. After an hour-long architecture sync, you spend twenty minutes fixing the transcript by hand.',
    },
    {
      title: 'Spoken MR feedback vanishes after the call',
      text: 'During standups and code reviews, the team agrees on edge cases, yet only half of them reach the ticket. By evening, nobody remembers who asked to keep a retry or defer a database migration.',
    },
    {
      title: 'Incident timelines are hard to reconstruct',
      text: 'Postmortems depend on the exact sequence of hypotheses and timestamps. Scrubbing through an hour-long video recording to find one remark about a connection timeout wastes engineering time.',
    },
    {
      title: 'Canned summaries miss your repository context',
      text: 'Built-in recaps from cloud recorders have zero visibility into your codebase or open branches. They smooth over the exact technical caveats that later cause production outages.',
    },
  ],
  workflowTitle: 'How Pisa fits into an engineering workflow',
  workflowLead: 'From morning standups and sprint planning to updating tickets and code in your IDE',
  steps: [
    {
      title: 'Bot-free recording in any call app',
      text: 'Pisa captures your microphone and Mac system audio on separate tracks with acoustic echo cancellation. It works with Zoom, Google Meet, Microsoft Teams, Slack huddles, and browser calls directly from macOS, supports global shortcuts, and includes the Graphite dark theme.',
    },
    {
      title: 'Clean transcripts with a team dictionary',
      text: 'The built-in technical vocabulary preserves terms like API, PostgreSQL, MR, and LLM out of the box. Fix internal microservices, teammates’ surnames, and niche acronyms once and save them in Dictionary.',
    },
    {
      title: 'Voices, speaker filtering, and waveform search markers',
      text: 'Label your tech lead, backend engineer, and SRE in Voices so future transcripts filter by speaker automatically. During incident reviews, in-meeting search highlights matches in text and places markers on the waveform for instant playback.',
    },
    {
      title: 'Context for Claude Code, Cursor, plus Markdown and PDF export',
      text: 'Connect the local MCP server with one command to cross-check spoken decisions against your git diff and get clickable <code>pisa://</code> links to the exact second of audio. Export finished postmortems or notes to Markdown, formatted PDF, or M4A audio in one click.',
    },
  ],
  aiSection: {
    title: 'What an AI agent can do with engineering meetings',
    lead: 'Pisa skips generic recaps and hands your IDE or terminal agent accurate transcripts with timestamps and speaker names. Your agent checks spoken decisions directly against your repository, migrations, and open issues.',
    tabs: [
      {
        id: 'arch-diff',
        label: 'Code check',
        prompt: 'We changed the queue architecture in yesterday’s API Architecture Review. Compare the meeting decisions against the current branch.',
        toolTrace: 'pisa · search_transcripts "queue" → 5 lines · read_transcript',
        answerIntro: 'Two agreements from the review are still missing in the current branch:',
        bullets: [
          '<strong>Event deduplication</strong> — Alex asked for an idempotency key on <code>webhook_jobs</code>, which is absent in the new migration.',
          '<strong>Retry policy</strong> — the team settled on three attempts with exponential backoff before moving jobs to the DLQ.',
          '<strong>Dedicated worker</strong> — heavy PDF exports move out of the shared queue so notification SLAs stay intact.',
        ],
        sources: [
          'API Architecture Review · Alex · 19:14',
          'API Architecture Review · Daniel · 27:40',
        ],
      },
      {
        id: 'incident-timeline',
        label: 'Incident review',
        prompt: 'Build a timeline from yesterday’s billing postmortem and list every action item with its owner.',
        toolTrace: 'pisa · search_meetings "billing" → 2 meetings · read_transcript',
        answerIntro: 'The postmortem transcript captures the root cause and three follow-up tasks:',
        bullets: [
          '<strong>Root cause</strong> — the connection pool exhausted after deploying <code>v2.14.3</code> because read timeouts were unset.',
          '<strong>Grafana alerts</strong> — Maya will add a threshold on queued staging requests wired to the on-call channel.',
          '<strong>Load test</strong> — Daniel will run a fault-injection test with artificial gateway latency before the next release.',
        ],
        sources: [
          'Billing Postmortem · Daniel · 08:52',
          'Billing Postmortem · Maya · 34:18',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Pre-merge review',
        text: 'Check all API project meetings from the past week and list every constraint we promised to preserve before release. Compare that checklist against the changes in my current branch.',
      },
      {
        label: 'Weekly standup blockers',
        text: 'Read every morning Sprint Sync from Monday through Friday and list blockers that came up more than twice. Attach a pisa:// link to the exact line for each blocker.',
      },
      {
        label: 'Postmortem draft',
        text: 'Find yesterday’s incident review and reconstruct the chronology: when the issue was first spotted and what hypotheses we tested on the call. List all follow-up tasks and owners separately.',
      },
    ],
  },
  faq: [
    {
      q: 'How accurately does Pisa handle technical terms and acronyms?',
      a: 'Pisa includes a built-in technical dictionary, so terms like Kubernetes, PostgreSQL, API, MR, and SLA stay intact. Internal codenames or project-specific terms can be fixed once in Term Review and saved to Dictionary for future meetings.',
    },
    {
      q: 'Can I connect Pisa directly to Claude Code, Cursor, or Codex?',
      a: 'Yes. A read-only local stdio MCP server ships inside Pisa.app and connects with a single terminal command, giving your agent access to folders, meeting lists, and timestamped transcripts.',
    },
    {
      q: 'Will recording disturb teammates or show a bot in the call?',
      a: 'No. Pisa runs locally on your Mac without joining calls as a bot or participant, capturing your microphone and macOS system audio on separate tracks with echo cancellation.',
    },
    {
      q: 'What if part of a call was already recorded as an audio file?',
      a: 'Drag and drop M4A, WAV, or MP3 files directly into Pisa. Imported recordings are transcribed locally on Apple Silicon (8 GB+ RAM, macOS 15+) just like live calls and appear right in your library.',
    },
  ],
  related: ['ai-assistant-mcp', 'product-management', 'corporate-security-local-ai'],
};
