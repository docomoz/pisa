export default {
  slug: 'custdev-and-interviews',
  category: 'Research & Business',
  navTitle: 'User & UX Interviews',
  seoTitle: 'User & UX Interview Transcription on Mac Without Bots — Pisa',
  seoDescription: 'Record customer discovery and UX interviews locally on Mac with no bot in the call. Import M4A or MP3, verify verbatim quotes, and find patterns via MCP.',
  keywords: [
    'customer discovery transcription Mac',
    'UX interview transcription',
    'record user interviews without bot',
    'analyze user interviews MCP Obsidian',
    'search interview quotes with timestamps',
  ],
  badge: 'Research & Business',
  h1: 'Customer discovery and UX interview transcription with every verbatim quote intact',
  lead: 'Pisa records calls locally on your Mac with zero third-party bots and imports existing M4A, WAV, and MP3 files via drag-and-drop. Respondents stay focused on the conversation while you see speech balance, filter to their lines, and jump straight to any quote with <code>pisa://</code> links.',
  cardSummary: 'Speech balance and respondent filter, cross-meeting quote search with snippets, synchronized waveform player, and MCP synthesis across interview series',
  screenshot: {
    src: '/assets/en/speaker-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Meeting Voices sheet in Pisa. Interview transcript lines on the left, respondent name labeling and voice profile saving on the right.',
    caption: 'Voice labeling in Pisa separates interviewer questions from the respondent\'s verbatim answers',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting and in-meeting search in Pisa. Snippet matches on the left, highlighted terms in the transcript and markers along the waveform.',
    caption: 'Cross-meeting search highlights exact customer wording and places markers directly on the waveform to verify quotes before writing your report',
  },
  problemsTitle: 'Why manual note-taking breaks customer discovery',
  problems: [
    {
      title: 'You cannot run an interview and type notes at the same time',
      text: 'Typing bullets during a call breaks eye contact and costs you follow-up questions. Afterward, memory leaves rough assumptions in place of the customer\'s exact words.',
    },
    {
      title: 'A call bot makes respondents guarded',
      text: 'An unfamiliar recording participant makes customers choose words carefully or ask who is storing the conversation. Pisa records your mic and system audio locally on Mac with zero extra participants in the call.',
    },
    {
      title: 'Old recordings sit unindexed in folders',
      text: 'Half of your interviews end up in phone voice memos or Zoom exports without text search. Nobody has time to scrub through 12 hours of audio to pull three quotes for a product review.',
    },
    {
      title: 'Cloud services mangle product and domain terms',
      text: 'Your screen names, pricing tiers, and internal workflows get turned into phonetic guesses. Without a verbatim quote linked to audio, it is hard to convince a team that a pain point is real.',
    },
  ],
  workflowTitle: 'From a series of calls to verified insights',
  workflowLead: 'Pisa gathers every interview into a single local library that is easy to review manually or analyze alongside an AI assistant',
  steps: [
    {
      title: 'Record calls or drag in an existing archive',
      text: 'Start recording on Mac during Zoom, Google Meet, Microsoft Teams, or Slack calls. Existing M4A, WAV, and MP3 files from field interviews drop straight into the window and organize cleanly into research folders.',
    },
    {
      title: 'Voices, speech balance, and waveform-marked search',
      text: 'Save your own voice once to track speech balance and filter down to the respondent\'s turns. Cross-meeting search highlights matches in context and drops markers onto the player waveform to jump straight to that second, while feature names stay accurate in Dictionary.',
    },
    {
      title: 'Hand an interview series to your AI agent',
      text: 'Connect Claude Code, Codex, or Cursor over local MCP and point it at your research folder. The assistant reads 10 to 15 transcripts at once, clusters recurring pain points, and surfaces verbatim lines.',
    },
    {
      title: 'Verify quotes and export interviews to PDF',
      text: 'Every <code>pisa://</code> link from your agent opens the exact second in the synchronized waveform player so you can hear tone and context. Auto-export keeps your Obsidian archive in sync, and individual interviews export cleanly as formatted PDFs.',
    },
  ],
  aiSection: {
    title: 'Synthesizing 10-15 interviews with verifiable quotes',
    lead: 'An AI agent handles scanning dozens of hours of transcripts while you stay in charge of the research. Ask questions across a discovery folder and get findings backed by links to exact lines in Pisa.',
    tabs: [
      {
        id: 'patterns',
        label: 'Patterns & pain points',
        prompt: 'Analyze all 12 interviews in the "B2B Onboarding" folder: which three friction points come up most often, and which quotes back them up?',
        toolTrace: 'pisa · list_folders · list_meetings "B2B Onboarding" → 12 meetings · read_transcript',
        answerIntro: 'Respondents stalled most frequently at three points during initial setup:',
        bullets: [
          '<strong>Excel lookup imports</strong> — 8 out of 12 participants abandoned setup at column mapping and called in an analyst.',
          '<strong>Role-based permissions</strong> — department leads were unsure whether contractors could see deal margins and delayed inviting their teams.',
          '<strong>Empty workspace</strong> — 6 respondents noted that without two sample projects, they could not tell how reports look on real data.',
        ],
        sources: ['Interview #04 · Liam · 11:48', 'Interview #07 · Maya · 19:25', 'Interview #11 · Ben · 08:14'],
      },
      {
        id: 'quotes',
        label: 'Hypothesis validation',
        prompt: 'Find every mention of "manual export" and "spreadsheet reconciliation" across all interviews — who is actually willing to pay to solve this?',
        toolTrace: 'pisa · search_transcripts "manual export" · search_transcripts "spreadsheet" → 19 lines',
        answerIntro: 'Operations directors showed clear willingness to pay, whereas frontline specialists pushed back on extra spend:',
        bullets: [
          '<strong>4-5 hours lost every Friday</strong> — two operations leads walked through assembling weekly numbers by hand before executive syncs.',
          '<strong>Homegrown scripts kept breaking</strong> — three teams had tried macros that stopped working whenever export schemas changed.',
          '<strong>Individual contributors lacked budget</strong> — four specialists called the routine annoying while admitting they would not pay extra to save an hour.',
        ],
        sources: ['Interview #02 · Claire · 23:10', 'Interview #09 · Ethan · 31:42'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Pain-point table across an interview batch',
        text: 'Read the transcripts in the "May Discovery" folder via Pisa MCP. Build a table with each hypothesis, how many respondents confirmed or disproved it, and 1-2 verbatim quotes with timestamps and pisa:// links.',
      },
      {
        label: 'Pull exact quotes for a deck',
        text: 'Search the last 10 user interviews for exact phrases describing why people left their previous tool. List verbatim quotes with speaker names and pisa:// links.',
      },
      {
        label: 'Sync research notes in Obsidian',
        text: 'Using recent transcripts in the "Checkout UX Study" folder, update my Obsidian findings note: add new observations, separate customer facts from my leading questions, and keep pisa:// links intact.',
      },
    ],
  },
  faq: [
    {
      q: 'Can I transcribe interviews recorded earlier on a voice memo app or Zoom?',
      a: 'Yes, drag and drop existing M4A, WAV, or MP3 files into the Pisa window and organize them into research folders. The app transcribes the audio locally on your Mac, separates turns by speaker, and adds everything to your library for cross-meeting search with in-context snippets and MCP access.',
    },
    {
      q: 'Will respondents see a recording bot join the call?',
      a: 'No, Pisa runs locally on your Mac and never adds third-party bots to a call. You should still let the participant know you are recording at the start of the interview for legal and ethical compliance.',
    },
    {
      q: 'How can I separate my questions from the respondent\'s answers quickly?',
      a: 'Your microphone and system audio record onto separate tracks, keeping your lines distinct from the other side. Label your voice as Me and the respondent by name or participant ID in Voices, then toggle the speaker filter and watch speech balance to keep the interviewer talking less than the customer.',
    },
    {
      q: 'Where is it easiest to store and review 15 transcripts together?',
      a: 'Enable automatic Markdown export to your Obsidian vault folder, or connect an AI agent to your Pisa library over local MCP. Whenever you fix a term or speaker name inside Pisa, the exported Markdown file updates automatically.',
    },
  ],
  related: ['product-management', 'obsidian-knowledge-base', 'ai-assistant-mcp'],
};
