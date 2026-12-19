export default {
  slug: 'ai-assistant-mcp',
  category: 'AI & Knowledge Base',
  navTitle: 'AI Assistant & MCP',
  seoTitle: 'Meeting Transcripts for Claude Code and Cursor via MCP — Pisa',
  seoDescription: 'Built-in read-only local stdio MCP server inside Pisa gives Claude Code, Codex, Cursor, BB, and Hermes access to meeting transcripts with pisa:// links.',
  keywords: [
    'MCP server for meeting transcripts',
    'connect meetings to Claude Code',
    'Pisa MCP for Cursor and Codex',
    'search transcripts with AI agent',
  ],
  badge: 'AI & Knowledge Base',
  h1: 'Connect your meetings to your AI agent via MCP',
  lead: 'Pisa skips canned auto-summaries because a standalone recorder has zero visibility into your tasks, codebase, and emails. A local MCP server ships right inside the app, giving Claude Code, Codex, Cursor, BB, and Hermes direct access to your meeting library.',
  cardSummary: 'Local stdio MCP inside Pisa.app, five read-only search tools, and clickable pisa:// links to exact lines',
  screenshot: {
    src: '/assets/en/settings-mcp.png',
    width: 1779,
    height: 1408,
    alt: 'Pisa Settings, Export & MCP tab showing Markdown auto-export and local MCP server setup for Codex, Claude Code, and JSON.',
    caption: 'Settings → Export & MCP toggles client access and provides ready-to-copy server paths and configs',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting search in Pisa. Folders and matched meetings with snippets on the left, highlighted matches inside the transcript and waveform markers in the center.',
    caption: 'Browse folders and full-text search in the app while your AI agent queries the exact same meetings over MCP',
  },
  problemsTitle: 'Why built-in recorder summaries fall short',
  problems: [
    {
      title: 'Standalone recaps miss your real work context',
      text: 'An isolated summarizer cannot read your repository, PRDs, or inbox. It outputs vague paragraphs that you still have to verify line by line.',
    },
    {
      title: 'Static notes cannot answer follow-up questions',
      text: 'A fixed bullet list after a call will not tell you when the team slipped a deadline or who agreed to pay down tech debt last month. You end up digging through old docs and searching manually.',
    },
    {
      title: 'No direct path back to the exact audio',
      text: 'When a summary gets a nuance wrong, finding the real wording without a timestamped link takes minutes of scrubbing. Relying on unverified summaries in high-stakes decisions is risky.',
    },
    {
      title: 'Uploading a meeting archive to SaaS clouds is risky',
      text: 'Many integrations require shipping raw audio or your entire transcript history to third-party servers. For client work and NDA projects, that is often a non-starter.',
    },
  ],
  workflowTitle: 'How Pisa’s local MCP server works',
  workflowLead: 'The server binary ships inside Pisa.app and runs over stdio with zero open network ports',
  steps: [
    {
      title: 'One-line setup with zero extra packages',
      text: 'Point your client at <code>/Applications/Pisa.app/Contents/Helpers/pisa-mcp</code> via <code>claude mcp add</code> or <code>codex mcp add</code>. Your client spawns the process over stdio directly, requiring zero background daemons or network ports.',
    },
    {
      title: 'Five read-only tools',
      text: 'Your agent gets <code>list_folders</code>, <code>list_meetings</code>, <code>search_meetings</code>, <code>search_transcripts</code>, and <code>read_transcript</code> with date, folder, and speaker filters. Meetings in Trash stay hidden, and audio files or voice embeddings are never exposed.',
    },
    {
      title: 'Verify calls alongside code, specs, and emails',
      text: 'Work in Claude Code, Codex, Cursor, BB, or Hermes right inside your project directory. The agent decides which calls to inspect and cross-checks spoken words against your files.',
    },
    {
      title: 'Jump to the exact second via <code>pisa://</code>',
      text: 'Responses from <code>read_transcript</code> and <code>search_transcripts</code> include a <code>source_url</code> field with a <code>pisa://</code> link that opens the line in Pisa’s synchronized waveform player. Cross-meeting snippet search and keyboard shortcuts sit right alongside MCP for manual checks.',
    },
  ],
  aiSection: {
    title: 'Five MCP tools in real workflows',
    lead: 'Your agent avoids pulling the whole archive at once: it locates matching folders, meetings, or quotes first and reads surrounding context on demand. Choose whichever model fits your privacy bar—cloud, enterprise, or local on Mac.',
    tabs: [
      {
        id: 'mcp-search',
        label: 'Archive search',
        prompt: 'Find every mention of the exact phrase "release date" in the Clients folder from October and show surrounding context.',
        toolTrace: 'pisa · list_folders → search_transcripts "release date"',
        answerIntro: 'Found two October discussions with surrounding lines:',
        bullets: [
          '<strong>October 12</strong> — Alex noted that the release date depends on signing off the load-test environment.',
          '<strong>October 24</strong> — Maya confirmed a two-week shift in external launch to complete the security audit.',
          '<strong>Direct sources</strong> — each quote includes a <code>pisa://</code> link so you can replay the exact wording.',
        ],
        sources: [
          'Client Sync · Alex · 14:20',
          'October Status · Maya · 46:09',
        ],
      },
      {
        id: 'mcp-digest',
        label: 'Reply & spec check',
        prompt: 'Draft a client follow-up from yesterday’s call and compare the action items against our spec in <code>specs/</code>.',
        toolTrace: 'pisa · list_meetings → read_transcript',
        answerIntro: 'Follow-up draft ready; the transcript shows two differences from the written spec:',
        bullets: [
          '<strong>SSO authentication</strong> — on the call the client requested SAML, while the spec still lists OIDC.',
          '<strong>Pilot start date</strong> — both sides agreed to start the trial on the 1st ahead of full archive migration.',
          '<strong>Phase-one scope</strong> — launch includes three of the five reports listed in the document.',
        ],
        sources: [
          'Enterprise Presale · Me · 21:04',
          'Enterprise Presale · Daniel · 38:51',
        ],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Check transcript status via MCP',
        text: 'Use list_folders and list_meetings to find all calls from the last 7 days in my work folder. List the meetings and mark which ones already have a complete transcript.',
      },
      {
        label: 'Search speaker commitments',
        text: 'Run search_transcripts filtered by speaker Alex to find every line mentioning "budget" this quarter. Group matches by meeting and attach a pisa:// link to each quote.',
      },
      {
        label: 'Update docs from a call',
        text: 'Call read_transcript on today’s API Architecture Review and check what changed in our agreements. Propose targeted updates to README.md and the ADRs in this repository.',
      },
    ],
  },
  faq: [
    {
      q: 'Which MCP tools are built into Pisa?',
      a: 'Pisa exposes five read-only tools: list_folders, list_meetings, search_meetings, search_transcripts, and read_transcript. Agents can filter results by folder, speaker, and ISO 8601 date ranges.',
    },
    {
      q: 'Does pisa-mcp open a network port on my Mac?',
      a: 'No. The server runs locally over standard input/output (stdio) with no listening network port, and you can revoke access anytime with one toggle in Settings -> Export & MCP.',
    },
    {
      q: 'Are audio files or voice embeddings shared with the AI agent?',
      a: 'No. MCP responses never contain audio bytes, local file paths, or speaker voice embeddings—only saved transcript text, speaker names, transcript quality metadata, and pisa:// links.',
    },
    {
      q: 'What happens to my data if I connect a cloud LLM?',
      a: 'Pisa passes requested transcript excerpts only to your local MCP client. If that client sends prompts to a cloud model, excerpt text goes to that model provider, so keeping data inside your perimeter also depends on your client’s model routing, history sync, and logging settings.',
    },
  ],
  related: ['obsidian-knowledge-base', 'it-meetings', 'corporate-security-local-ai'],
};
