export default {
  slug: 'product-management',
  category: 'Management',
  navTitle: 'Product Meetings',
  seoTitle: 'Product Syncs, Grooming & PRD Verification on Mac — Pisa',
  seoDescription: 'On-device Mac recording for product syncs, backlog grooming, and release reviews. Cross-check spoken decisions against PRDs via AI agent with pisa:// links.',
  keywords: [
    'product meeting transcription Mac',
    'backlog grooming and release review notes',
    'cross-check calls against PRD with AI',
    'timestamped stakeholder quotes',
  ],
  badge: 'Management',
  h1: 'Product syncs, grooming, and PRD verification',
  lead: 'A product manager moves through five calls a day with stakeholders, design, and engineering. Pisa records every session locally on your Mac so your AI agent can quickly check spoken agreements against your brief and lock down scope.',
  cardSummary: 'Capture scope, edge-case constraints, and open questions, then verify decisions against your PRD via AI',
  screenshot: {
    src: '/assets/en/meeting.png',
    width: 2316,
    height: 1408,
    alt: 'Meeting window in Pisa. Folders and date-grouped recordings on the left, synchronized waveform player and transcript in the center, and speaker talk-time balance on the right.',
    caption: 'Product folders, date-grouped meetings, synchronized waveform player, and speaker talk-time balance',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting search in Pisa. Folders and matching meetings with snippets on the left, highlighted matches in the transcript and markers on the waveform in the center.',
    caption: 'Cross-meeting search and waveform markers jump straight to the exact stakeholder quote in one click',
  },
  problemsTitle: 'Where context slips between calls and releases',
  problems: [
    {
      title: 'Tracker tickets drift away from what was agreed',
      text: 'After backlog grooming, the main goal makes it into the PRD, while caveats about legacy pricing tiers or permission rules stay out of sight. Engineering only discovers them at pre-release demo.',
    },
    {
      title: 'Hard to prove who signed off on scope and when',
      text: 'Two weeks later, stakeholders shift expectations and claim a constraint was never discussed. Without an exact quote and timestamp, you either concede scope or pull everyone back into another meeting.',
    },
    {
      title: 'Manual note-taking breaks your focus in discussions',
      text: 'Typing bullet points mid-debate makes you miss counterarguments and nuance. Your notes end up dry and fail to capture why the team chose one trade-off over another.',
    },
    {
      title: 'Decisions pile up while open questions stall',
      text: 'Dozens of agreements accumulate across features every week, and several lack a clear owner. On the next Sprint Sync, the team restarts the same debate from scratch.',
    },
  ],
  workflowTitle: 'How to connect calls to an up-to-date product brief',
  workflowLead: 'Four steps to ensure every meeting decision matches your spec and links back to the audio',
  steps: [
    {
      title: 'Quiet recording on every product call',
      text: 'Start Pisa before syncs, grooming sessions, and release reviews without inviting a bot into the room. Your microphone and Mac system audio record locally on separate tracks.',
    },
    {
      title: 'Product dictionary, folders, and speaker filtering',
      text: 'Organize calls into product folders via drag-and-drop, and save feature names and teammates in Dictionary and Voices. Every completed meeting displays talk-time balance and lets you filter lines by stakeholder.',
    },
    {
      title: 'Obsidian auto-export and formatted PDFs for stakeholders',
      text: 'Turn on Markdown auto-export to sync notes straight into your Obsidian project vault, or export a formatted PDF for stakeholders. Updating a speaker name or product term in Pisa refreshes the Markdown file automatically.',
    },
    {
      title: 'PRD checks, waveform markers, and <code>pisa://</code> links',
      text: 'Your AI agent compares transcripts against your requirements page via MCP, while in-app search marks matches right on the audio waveform. Clicking a waveform marker or <code>pisa://</code> link jumps straight to that second of audio.',
    },
  ],
  aiSection: {
    title: 'How an AI agent audits product commitments',
    lead: 'Your agent reads your brief, workspace files, and Pisa’s full transcript library together. It flags constraints missing from the document and attributes each one to the person who raised it.',
    tabs: [
      {
        id: 'prd-sync',
        label: 'PRD audit',
        prompt: 'Compare yesterday’s Release Review against our PRD in <code>docs/billing-prd.md</code>: which spoken constraints are missing from the doc?',
        toolTrace: 'pisa · search_meetings "billing" → read_transcript',
        answerIntro: 'Three constraints from the call are still missing in the PRD:',
        bullets: [
          '<strong>Enterprise rollback</strong> — Maya asked to keep a feature-flag rollback for legacy B2B accounts for at least one billing cycle.',
          '<strong>Archived plan limits</strong> — Alex confirmed that pricing and quotas on archived tiers stay locked until January.',
          '<strong>Open legal item</strong> — legal has not delivered the annual billing terms copy yet; the deadline moved to Friday.',
        ],
        sources: [
          'Release Review · Maya · 27:33',
          'Release Review · Alex · 39:10',
        ],
      },
      {
        id: 'grooming-scope',
        label: 'Grooming scope',
        prompt: 'What did we cut from the MVP scope during Onboarding Grooming, and who owns the open questions?',
        toolTrace: 'pisa · list_meetings · search_transcripts "MVP" → 6 lines',
        answerIntro: 'The team narrowed the first iteration down to the core onboarding flow:',
        bullets: [
          '<strong>Deferred past MVP</strong> — CSV contact import and custom roles moved to phase two to hit the quarterly launch window.',
          '<strong>Activation metric</strong> — agreed to define activation as completing the first project within 48 hours.',
          '<strong>Follow-up item</strong> — Rachel will verify the mobile traffic share with support by Thursday.',
        ],
        sources: [
          'Onboarding Grooming · Me · 12:05',
          'Onboarding Grooming · Rachel · 41:19',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Audit a brief against a call',
        text: 'Read the transcript from our latest Sprint Sync and compare it with the brief file. List every requirement discussed on the call that is missing from the document.',
      },
      {
        label: 'Decision and quote log',
        text: 'Find every meeting this month mentioning the new pricing launch and build a chronological decision log. Include stakeholder names and exact timestamps for each quote.',
      },
      {
        label: 'Agenda for the next sync',
        text: 'Pull all open questions from the past three grooming sessions that lack an owner or due date. Group them by topic so I can put them on the next Sprint Sync agenda.',
      },
    ],
  },
  faq: [
    {
      q: 'Why does Pisa skip a built-in "Summarize" button?',
      a: 'A standalone recorder cannot see your PRDs, issue tracker, or emails, so canned recaps stay generic. Pisa connects transcripts via local MCP to your AI agent, which already has your project files and verifies details accurately.',
    },
    {
      q: 'How do I locate one stakeholder quote inside a long meeting?',
      a: 'Use cross-meeting search with context snippets or filter lines by speaker inside the meeting view: clicking any match starts synchronized waveform playback at that exact second. Through MCP, your AI agent also returns clickable pisa:// links.',
    },
    {
      q: 'Can I keep meeting transcripts inside my Obsidian product vault?',
      a: 'Yes. Enable Markdown auto-export in Settings -> Export & MCP and point it at any folder, including an Obsidian vault. Fixing a speaker name or product term in Pisa updates the exported Markdown file automatically.',
    },
    {
      q: 'Does Pisa remember our internal feature names and metrics?',
      a: 'Yes. Its built-in vocabulary already preserves product metrics like KPI, MAU, and SLA, and you can fix internal feature or plan names once in Term Review and save them to Dictionary.',
    },
  ],
  related: ['custdev-and-interviews', 'project-management-and-analytics', 'ai-assistant-mcp'],
};
