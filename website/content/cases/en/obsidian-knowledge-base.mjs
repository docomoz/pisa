export default {
  slug: 'obsidian-knowledge-base',
  category: 'AI & Knowledge Base',
  navTitle: 'Obsidian & Markdown',
  seoTitle: 'Auto-Export Meeting Transcripts to Obsidian & Markdown — Pisa',
  seoDescription: 'Pisa saves meeting transcripts straight to your Obsidian vault as Markdown with speaker names and timestamps. Speaker or term edits update files automatically.',
  keywords: [
    'auto-export meeting transcripts to Obsidian',
    'save transcripts as Markdown on Mac',
    'Obsidian meeting knowledge base',
    'Pisa and Obsidian with AI agent',
    'local Markdown call archive',
  ],
  badge: 'AI & Knowledge Base',
  h1: 'Auto-export meeting transcripts straight to your Obsidian vault as Markdown',
  lead: 'Every transcript from Pisa lands in your chosen folder as a clean Markdown file complete with speaker names and timestamps. Whenever you rename a voice or fix a term in the app, the corresponding note in Obsidian updates automatically.',
  cardSummary: 'Auto-saving meetings to Markdown with names and timestamps, live file updates, and local AI integration',
  screenshot: {
    src: '/assets/en/settings-mcp.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Export & MCP section. Folder picker for automatic Markdown export and configuration details for the local stdio MCP server.',
    caption: 'A single Settings screen configures automatic Obsidian Markdown export and the local read-only MCP server',
  },
  secondaryScreenshot: {
    src: '/assets/en/meeting.png',
    width: 2316,
    height: 1408,
    alt: 'Pisa meeting window in light mode showing folders and date-grouped meetings on the left, waveform player and transcript in the center, and talk balance on the right.',
    caption: 'Folders and speaker labels keep your library tidy while name and term edits sync straight to your Obsidian Markdown files',
  },
  problemsTitle: 'Why meeting notes rarely stick in a knowledge base',
  problems: [
    {
      title: 'Manual exports get dropped after a week',
      text: 'Clicking Export after every call, inventing a filename, and moving it into the right directory quickly becomes a chore. Half of your meetings stay trapped inside the recorder while your Obsidian vault goes stale.',
    },
    {
      title: 'Corrections have to be made in two places',
      text: 'You export a note, then realize Speaker 2 is David and a service name was misspelled. Editing both the recorder app and the Markdown file by hand doubles the cleanup work.',
    },
    {
      title: 'Plain text loses voice context and timing',
      text: 'A wall of unlabeled text gives you zero clue who pitched an idea a month later. Without timestamps and speaker attributions, you cannot quickly check tone or intent in the original audio.',
    },
    {
      title: 'Proprietary cloud formats lock up your history',
      text: 'When transcripts live only inside a subscription web app, you cannot link them with backlinks to projects, tasks, and daily notes. Plain local Markdown files keep your archive portable and future-proof.',
    },
  ],
  workflowTitle: 'Connect Pisa, Obsidian, and your AI agent',
  workflowLead: 'Build an open local archive of plain Markdown files that both humans and coding agents can read',
  steps: [
    {
      title: 'Point auto-export to a folder in your Obsidian vault',
      text: 'Open Pisa Settings → Export & MCP and select a folder inside your vault, such as <code>Meetings/</code>. New recordings and imported audio files appear there automatically as soon as local transcription finishes.',
    },
    {
      title: 'Label voices and fix terms inside Pisa',
      text: 'When you assign a speaker’s name or save a correction through Dictionary, Pisa rewrites the linked Markdown file on disk. Your Obsidian notes stay in sync with zero manual copy-pasting.',
    },
    {
      title: 'Link notes, export PDFs for teammates, and jump to audio',
      text: 'Reference meeting files from daily notes and project hubs, or share a polished document with colleagues outside Obsidian via Share → Transcript as PDF…. Clicking any line or search marker on the waveform plays audio from that exact timestamp.',
    },
    {
      title: 'Connect a local AI agent across both layers',
      text: 'Claude Code, Codex, or Cursor can read your project notes directly in Obsidian and query Pisa’s library over the local stdio MCP server. Agents cross-check ideas from your notes against verbatim quotes and return <code>pisa://</code> links.',
    },
  ],
  aiSection: {
    title: 'Obsidian for long-term memory, Pisa MCP for precise lookup',
    lead: 'With project notes in Markdown and your call library exposed over local read-only MCP, an AI agent works across both sources at once. It updates project pages with verified decisions and preserves deep links back to the original audio.',
    tabs: [
      {
        id: 'daily-note',
        label: 'Daily note',
        prompt: 'Summarize today’s meetings for my November 12 Obsidian daily note: include decisions, action items assigned to me, and pisa:// links to key moments.',
        toolTrace: 'pisa · list_meetings Nov 12 · read_transcript → 4 meetings',
        answerIntro: 'Ready-to-paste Markdown block for your daily note:',
        bullets: [
          '<strong>Mobile client release</strong> — pushed code freeze to Wednesday to land the auth fix (confirmed by Ben and Elena).',
          '<strong>My action item</strong> — update the API rate-limit page in the knowledge base by Friday and ping the QA channel.',
          '<strong>Design sync</strong> — kept the existing table component until next quarter; added a <code>pisa://</code> link to Sarah’s reasoning.',
        ],
        sources: ['Release Sync · Elena · 10:15', 'Design Review · Sarah · 27:40'],
      },
      {
        id: 'project-moc',
        label: 'Project hub',
        prompt: 'Compare our Projects/Billing-v2.md note in Obsidian against the last five billing meetings: which decisions in the note are now outdated?',
        toolTrace: 'pisa · search_meetings "billing" → 5 meetings · search_transcripts "Billing"',
        answerIntro: 'Found three discrepancies between the project page and recent calls:',
        bullets: [
          '<strong>Receipt provider changed</strong> — the note still lists the legacy vendor, even though the team picked the fallback gateway on November 8.',
          '<strong>New accounting constraint</strong> — finance asked to keep the current invoice PDF layout until year-end, which is missing from the Risks section.',
          '<strong>Rollout milestone shifted</strong> — moving the first 10% of accounts slipped to next sprint with Tom’s sign-off.',
        ],
        sources: ['Billing Architecture · Nov 8 · Tom · 15:22', 'Finance Sync · Nov 10 · Claire · 07:05'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Populate your daily note',
        text: 'Pull today’s meetings via Pisa MCP and build a "Call Summaries" section for my Obsidian daily note: concise decisions, my commitments, and pisa:// links to every key quote.',
      },
      {
        label: 'Update a teammate or topic dossier',
        text: 'Review recent meetings with Alex through Pisa MCP and update his Obsidian profile note: major themes from the last month, open questions, and topics for our next 1-on-1.',
      },
      {
        label: 'Audit stale project documentation',
        text: 'Compare the architecture overview in my Obsidian note against recent project call transcripts. List every requirement or decision the team changed on calls, complete with dates and verbatim quotes.',
      },
    ],
  },
  faq: [
    {
      q: 'What happens to the Markdown file if I rename a speaker in Pisa?',
      a: 'Pisa automatically updates the exported Markdown file in your configured folder. All lines from the renamed speaker and any terms corrected via the Dictionary refresh inside Obsidian right away.',
    },
    {
      q: 'Will Obsidian notes upload to the cloud if I pick a synced folder?',
      a: 'If your Obsidian vault lives inside iCloud Drive, Dropbox, or another cloud-synced directory, those services will sync the saved Markdown files as usual. For a strictly offline setup, choose a folder stored only on your Mac.',
    },
    {
      q: 'Why connect MCP if the transcripts are already in Obsidian as Markdown?',
      a: 'Over the read-only local stdio MCP server, an AI agent filters meetings by date, folder, or speaker without scanning hundreds of files manually and returns pisa:// deep links that jump directly to the matching moment in audio.',
    },
    {
      q: 'Can I export meetings recorded before turning on auto-export?',
      a: 'Yes. When you set up your export folder in Settings → Export & MCP, you can export existing meetings from your library and receive automatic Markdown updates for every new recording going forward.',
    },
  ],
  related: ['ai-assistant-mcp', 'custdev-and-interviews', 'managers-and-1on1'],
};
