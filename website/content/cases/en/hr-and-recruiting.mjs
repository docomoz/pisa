export default {
  slug: 'hr-and-recruiting',
  category: 'Research & Business',
  navTitle: 'Interviews & HR',
  seoTitle: 'Private Technical & HR Interview Recording on Mac — Pisa',
  seoDescription: 'Record technical and HR interviews locally on Mac with no call bot. Preserves engineering terminology and helps hiring managers draft evidence-based feedback.',
  keywords: [
    'record interviews on Mac without bot',
    'technical interview transcription',
    'local HR interview recording',
    'candidate feedback from transcript',
    'private interview transcription Mac',
  ],
  badge: 'Research & Business',
  h1: 'Interviews without a call bot and faster, evidence-based candidate feedback',
  lead: 'Pisa records technical and behavioral interviews right on your Mac, supporting English and Russian speech with engineering terms preserved verbatim. Recordings and candidate personal data stay off external clouds, helping hiring managers write grounded evaluations.',
  cardSummary: 'Natural conversation without bots, speech balance and candidate filter, accurate tech terms, and cross-interview search',
  screenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Terminology review and custom dictionary in Pisa. Transcript context on the left, replacement controls and Add to Dictionary button on the right.',
    caption: 'Built-in tech terminology and Dictionary keep frameworks, protocols, and stack acronyms accurate across interviews',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting and in-meeting search in Pisa. Snippet matches on the left, highlighted terms in the transcript and waveform markers.',
    caption: 'Cross-meeting search surfaces mentions of specific technologies, projects, and agreements across every candidate interview in seconds',
  },
  problemsTitle: 'What gets in the way of accurate candidate evaluation',
  problems: [
    {
      title: 'A call bot makes candidates tense',
      text: 'When a third-party bot joins a technical screen, applicants often stiffen up and stick to rehearsed answers. Local recording on Mac stays unobtrusive and keeps the conversation natural.',
    },
    {
      title: 'Personal data cannot go to public clouds',
      text: 'Candidates share their current employer, compensation expectations, and NDA project details. Uploading that audio to public web tools creates unnecessary risk for HR and InfoSec.',
    },
    {
      title: 'Feedback gets written from memory at day\'s end',
      text: 'After three back-to-back interviews, answers from different applicants blur together. Scorecards end up with vague impressions like "weak system design" lacking concrete examples.',
    },
    {
      title: 'Cloud transcribers mangle the tech stack',
      text: 'Engineers mention frameworks, architectural patterns, and metrics every few seconds. Generic speech-to-text mangles terms like Kafka, gRPC, and SLA into unrecognizable guesses.',
    },
  ],
  workflowTitle: 'How to run hiring with Pisa',
  workflowLead: 'A single workflow for recruiters, tech leads, and hiring managers with zero manual post-call transcription',
  steps: [
    {
      title: 'Start recording or import existing audio',
      text: 'Pisa works with Zoom, Google Meet, Microsoft Teams, Slack, and Telegram without plugins or bots, organizes calls into role folders, and imports M4A, WAV, and MP3 files. When switching to AirPods or another microphone mid-call, Pisa reconnects and continues recording (a brief gap may occur, while audio recorded before the switch stays safe).',
    },
    {
      title: 'Keep stack terms, speech balance, and voices straight',
      text: 'The built-in IT glossary preserves frameworks, protocols, and acronyms as spoken, and internal project names can be added to Dictionary. Label teammates once in Voices to see speech balance right away and filter any interview down to the candidate\'s answers.',
    },
    {
      title: 'Draft feedback for your ATS and hiring manager',
      text: 'Copy the transcript in one click for your ATS scorecard, export a formatted PDF for the hiring manager, or ask an AI agent via MCP to map answers to your competency rubric. Pisa passes transcript text only to your local MCP client, so keeping data inside your perimeter depends on choosing a local or corporate model plus verifying client routing, history sync, and logging.',
    },
    {
      title: 'Verify answers and re-listen before an offer',
      text: 'Cross-meeting search highlights matches in context and places markers on the player waveform, while <code>pisa://</code> links open the recording at the exact timestamp. Hiring managers hear the candidate\'s original reasoning even when they missed the screening call.',
    },
  ],
  aiSection: {
    title: 'Structured feedback and finalist comparison with zero distortion',
    lead: 'Pisa passes only saved transcript text to your agent over local stdio, while audio never leaves your Mac. You get an evidence-backed summary aligned to your hiring rubric.',
    tabs: [
      {
        id: 'feedback',
        label: 'Feedback draft',
        prompt: 'Draft feedback from today\'s Senior Backend interview with Ethan using our rubric: Go, databases, architecture, and communication.',
        toolTrace: 'pisa · search_meetings "Ethan" · read_transcript → 48 min',
        answerIntro: 'Evidence-based summary tied to timestamps from the interview:',
        bullets: [
          '<strong>Go and concurrency</strong> — walked clearly through debugging a goroutine leak in production and justified switching to a bounded worker pool.',
          '<strong>Databases</strong> — explained PostgreSQL table partitioning in depth, though struggled when estimating selectivity for a composite index.',
          '<strong>Communication and ownership</strong> — candidly owned a past migration mistake lacking a rollback plan and detailed the release checklist changes that followed.',
        ],
        sources: ['Tech Screen · Ethan · 12:18', 'Tech Screen · Ethan · 29:04', 'Tech Screen · Ethan · 41:50'],
      },
      {
        id: 'compare',
        label: 'Finalist comparison',
        prompt: 'Compare how our two Product Analyst finalists, Lucas and Rachel, answered questions on A/B testing and working with stakeholders.',
        toolTrace: 'pisa · search_transcripts "A/B" · search_transcripts "stakeholder" → 2 meetings',
        answerIntro: 'Key differences across both final-round transcripts:',
        bullets: [
          '<strong>Experiment design</strong> — Rachel explained MDE selection and peeking controls in detail, whereas Lucas stayed at a high-level overview of metrics.',
          '<strong>Pushback with business partners</strong> — Lucas cited two specific cases where a SQL funnel check prevented shipping an unvalidated feature.',
          '<strong>Follow-up check</strong> — worth verifying Rachel\'s hands-on experience building complex analytics marts independently.',
        ],
        sources: ['Final Round Rachel · 18:30', 'Final Round Lucas · 24:12', 'Final Round Lucas · 36:45'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Screening brief for the hiring manager',
        text: 'Read the latest recruiter screen via Pisa MCP and extract current stack, motivation for switching, compensation expectations, work setup, and any red flags mentioned. Include pisa:// links for key answers.',
      },
      {
        label: 'Gap map after a technical screen',
        text: 'Analyze the technical interview transcript: list which topics from our rubric the candidate backed up with production examples, and where answers stayed shallow or deflected.',
      },
      {
        label: 'Context handoff to the final round',
        text: 'Based on the screening call and first technical interview, write 5 targeted questions for the final round to probe open uncertainties while skipping already verified topics.',
      },
    ],
  },
  faq: [
    {
      q: 'Where are interview recordings and candidate details sent?',
      a: 'Nowhere. Audio and transcripts stay locally on your Mac inside the macOS App Sandbox. Pisa sends transcript text only to your connected local MCP client, so using a local or internal corporate model with verified client routing, history sync, and logging keeps interview text inside your security perimeter too.',
    },
    {
      q: 'Can Pisa recognize English tech stack terms mixed into Russian speech?',
      a: 'Yes, Pisa transcribes English and Russian speech locally and includes a built-in dictionary of IT terms and companies. You can also add internal project names to Dictionary so technical terms and acronyms stay intact without translation.',
    },
    {
      q: 'How does Pisa handle panel interviews with two interviewers and a candidate?',
      a: 'Your microphone records onto its own track labeled Me, while teammates and the candidate come through the system audio track. Label your teammates once in Voices and Pisa automatically tags their voices in future interviews.',
    },
    {
      q: 'Can hiring managers listen back to an answer before a debrief?',
      a: 'Yes, agent summaries include pisa:// links, and Pisa\'s cross-meeting search with snippets and synchronized waveform player jump straight to the exact second when you click a line or waveform marker. You can also check speech balance and filter to the candidate to review only their answers.',
    },
  ],
  related: ['managers-and-1on1', 'it-meetings', 'corporate-security-local-ai'],
};
