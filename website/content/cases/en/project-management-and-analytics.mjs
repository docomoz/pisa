export default {
  slug: 'project-management-and-analytics',
  category: 'Management',
  navTitle: 'Project Management & Analytics',
  seoTitle: 'Meeting Transcripts for PMs & Systems Analysts on Mac — Pisa',
  seoDescription: 'Record status and requirements calls locally on Mac in Pisa. Keep a system dictionary and generate action items, risks, and specs via AI with pisa:// links.',
  keywords: [
    'meeting transcription for systems analysts',
    'create meeting minutes from audio on Mac',
    'extract requirements from calls with AI',
    'track project statuses and risks',
    'Pisa MCP for project managers',
  ],
  badge: 'Management',
  h1: 'Requirements gathering, status updates, and meeting notes with zero lost details',
  lead: 'Systems analysts and project managers stop losing integration edge cases, constraints, and target dates between calls. Pisa maintains a dictionary of your internal systems while an AI agent turns transcripts into structured minutes, requirements, risk logs, and issue-tracker tickets linked via <code>pisa://</code>.',
  cardSummary: 'System and integration dictionary, status minutes, requirements capture, and tracker tickets verified with <code>pisa://</code>',
  screenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Term Review in Pisa showing extracted transcript terms on the left, matching lines on the right, and a field to correct spellings across the entire meeting.',
    caption: 'Term Review fixes service, microservice, and entity names across the whole transcript in a single pass',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting and in-meeting search in Pisa showing snippets on the left and highlighted matches alongside the waveform player in the center.',
    caption: 'Cross-meeting search locates where a requirement or constraint was discussed with highlighted snippets in context',
  },
  problemsTitle: 'Why requirements and timelines drift after a call',
  problems: [
    {
      title: 'Edge cases disappear in fast integration talks',
      text: 'Backend names a queue limit, operations asks for an exception on legacy contracts, and security adds a review window. Half of those caveats vanish from a short summary before anyone writes the ticket.',
    },
    {
      title: 'Writing minutes eats another thirty minutes',
      text: 'After an hour-long status meeting, a PM has to reconstruct who took which blocker and which dates were tentative. With three or four calls a day, writing recaps gets pushed to late evening.',
    },
    {
      title: 'System acronyms break search later on',
      text: 'Internal module codes, API endpoints, and database table names get mangled by generic transcription. Two weeks later, searching for a specific contract decision comes up empty.',
    },
    {
      title: 'Teams disagree on what was approved',
      text: 'Engineering remembers one scope boundary while stakeholders recall another, and brief bullet points lack exact wording. Without a link to the audio second, debates stall on who misheard whom.',
    },
  ],
  workflowTitle: 'From spoken discussion to clear specs and tickets',
  workflowLead: 'Skip manual recap writing and verify every disputed requirement straight from the original quote',
  steps: [
    {
      title: 'Record status syncs and requirements workshops locally',
      text: 'Pisa records Zoom, Google Meet, Microsoft Teams, Slack, and browser calls locally on Apple Silicon Macs (8 GB+ RAM, macOS 15+) and groups your library by date. Drag meetings into project folders and use Voices to separate input from the analyst, tech lead, and stakeholder.',
    },
    {
      title: 'Standardize system names in Dictionary',
      text: 'Right after kickoff, fix internal service, entity, and module names in Term Review and save them to Dictionary. Every subsequent call across the project keeps those spellings consistent.',
    },
    {
      title: 'Generate minutes via MCP, copy once, or export PDF',
      text: 'Your AI agent reads the transcript from Pisa alongside project docs to break out requirements, risks, and draft tickets. Share raw notes with one-click copy, export a formatted document via Share → Transcript as PDF…, or save M4A audio and Markdown.',
    },
    {
      title: 'Verify numbers and owners on the waveform via <code>pisa://</code>',
      text: 'Before publishing minutes, click a <code>pisa://</code> link from your agent or a search marker on the waveform, filtered to the relevant speaker. Audio cues immediately to that timestamp so you can confirm figures, statuses, and owners.',
    },
  ],
  aiSection: {
    title: 'Minutes, risk register, and spec checks in one thread',
    lead: 'When an AI agent can read both your Pisa library and project documents, it quickly spots contradictions between what was agreed on a call and what is written in the specification.',
    tabs: [
      {
        id: 'requirements',
        label: 'Requirements & risks',
        prompt: 'Analyze today’s EDI integration call: extract API requirements, open questions, and schedule risks with links to the exact quotes.',
        toolTrace: 'pisa · search_meetings "EDI" · read_transcript → 52 min',
        answerIntro: 'Structured takeaways for the ticket spec and cross-team follow-up:',
        bullets: [
          '<strong>Retry requirement</strong> — when the external gateway times out, documents must enter a retry queue every 5 minutes for up to 24 hours.',
          '<strong>Open question</strong> — clarify whether our service or the client adapter signs batch exports; David will confirm by Tuesday.',
          '<strong>Schedule risk</strong> — the partner’s sandbox refreshes only on Fridays, pushing end-to-end testing back by at least one week.',
        ],
        sources: ['EDI Integration · Hannah · 14:05', 'EDI Integration · David · 31:22', 'EDI Integration · Sam · 46:18'],
      },
      {
        id: 'status-protocol',
        label: 'Status minutes',
        prompt: 'Draft the weekly status minutes for the B2B Portal project: what shipped, current blockers, and tickets needed for next week.',
        toolTrace: 'pisa · list_meetings "B2B Portal" → latest meeting · read_transcript',
        answerIntro: 'Status recap ready to share with the team and file into your tracker:',
        bullets: [
          '<strong>Shipped this sprint</strong> — rolled out payment ledger export and resolved security findings on access logging.',
          '<strong>Active blocker</strong> — report layout sign-off with finance is paused over tax rounding rules, blocking frontend completion.',
          '<strong>Tracker tickets</strong> — three tasks for backend, analytics, and QA with owners and a Thursday 4:00 PM checkpoint.',
        ],
        sources: ['B2B Portal Status · Elena · 08:40', 'B2B Portal Status · Mark · 25:55'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'One-minute meeting minutes',
        text: 'Read today’s meeting via Pisa MCP and write concise minutes: attendees, decisions made, an action-item table (task, owner, due date), and open questions with pisa:// links.',
      },
      {
        label: 'Audit a spec against a call',
        text: 'Compare yesterday’s requirements call transcript against my spec file in the repository. Flag any constraints, edge cases, or deferred items that never made it into the document.',
      },
      {
        label: 'Break discussions into tracker tickets',
        text: 'Extract all action items and tech-debt commitments agreed across the last two project calls. Format each as a ticket title, context summary, acceptance criteria, and a pisa:// link to the discussion.',
      },
    ],
  },
  faq: [
    {
      q: 'Does Pisa recognize internal system names and technical acronyms?',
      a: 'Yes. Pisa includes a built-in IT terminology reference plus a custom Dictionary for your service, team, and module names. Correct a term once across a transcript and save it for future English or Russian calls.',
    },
    {
      q: 'Can I quickly verify who gave a deadline or approved a scope change?',
      a: 'Yes. Once speakers are labeled in Voices, use cross-meeting search with context snippets or filter the transcript by speaker. Clicking a result or a pisa:// link cues the waveform player straight to that second.',
    },
    {
      q: 'What if multiple projects are discussed on the same call?',
      a: 'Ask your AI agent over the local read-only stdio MCP server to split the transcript by topic and summarize decisions per project. You can also enable automatic Markdown export for Obsidian in Settings → Export & MCP.',
    },
    {
      q: 'Is Pisa safe for confidential project and client meetings?',
      a: 'Audio and transcripts stay locally on your Mac using on-device models (~5.5 GB) with zero cloud uploads by Pisa. When using MCP, Pisa passes text to your chosen local client, so overall data boundaries depend on that client’s model routing, history sync, and logging settings.',
    },
  ],
  related: ['product-management', 'it-meetings', 'sales-and-account-management'],
};
