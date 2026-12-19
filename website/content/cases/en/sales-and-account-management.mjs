export default {
  slug: 'sales-and-account-management',
  category: 'Research & Business',
  navTitle: 'Sales & Client Calls',
  seoTitle: 'Record & Transcribe Sales Calls and Demos on Mac — Pisa',
  seoDescription: 'Record client calls and demos on Mac across Zoom, Meet, and Teams. Custom product dictionary, talk-time balance, and CRM follow-ups via local MCP.',
  keywords: [
    'record sales calls on Mac',
    'B2B demo call transcription',
    'follow-up email from call transcript',
    'custom company dictionary for transcription',
    'track deal commitments across calls',
  ],
  badge: 'Research & Business',
  h1: 'Client calls, objections, and accurate follow-ups with every detail intact',
  lead: 'Pisa works with any call app on your Mac — Zoom, Google Meet, Microsoft Teams, Slack Huddles, or browser meetings. A custom dictionary preserves company and product names, talk-time balance shows the split between rep and buyer, and transcripts copy in one click or feed straight into an AI agent for follow-up emails and CRM notes.',
  cardSummary: 'Rep-to-buyer talk balance, decision-maker filtering, one-click transcript copy, and cross-meeting deal history search',
  screenshot: {
    src: '/assets/en/term-labeling.png',
    width: 2006,
    height: 1408,
    alt: 'Term Review in Pisa showing extracted transcript terms on the left, matching lines on the right, and an input to save corrected spellings to the Dictionary.',
    caption: 'Term Review and the Dictionary keep client names, product lines, and industry terms consistent across every deal',
  },
  secondaryScreenshot: {
    src: '/assets/en/search.png',
    width: 2316,
    height: 1408,
    alt: 'Cross-meeting search in Pisa showing matching client calls with snippets on the left and highlighted phrases alongside waveform markers in the center.',
    caption: 'Library-wide search helps you pull up past negotiations, pricing discussions, and buyer commitments in seconds',
  },
  problemsTitle: 'Where deals stall and buyer trust slips',
  problems: [
    {
      title: 'Every buyer uses a different call tool',
      text: 'One prospect invites you to Zoom, another sends a Microsoft Teams link, and a third prefers Google Meet or a browser call. Single-platform bots and browser extensions keep breaking or missing meetings.',
    },
    {
      title: 'Demo promises drift from the follow-up email',
      text: 'An account executive agrees to check annual-billing terms while a solutions engineer quotes a pilot timeline — two hours later, half the specifics are missing from the recap. The client ends up asking what was actually agreed.',
    },
    {
      title: 'Edge-case objections get lost before handoff',
      text: 'During discovery, the buyer flags SLA clauses, ERP integration constraints, and security review lead times. When the account moves to an account manager, those caveats vanish and onboarding starts from scratch.',
    },
    {
      title: 'Product and client names break in transcripts',
      text: 'Generic speech-to-text mangles your module names, partner brands, and buyer titles. Weeks later, searching the call archive for a specific product tier returns zero matches.',
    },
  ],
  workflowTitle: 'Every deal stage tracked from discovery to renewal',
  workflowLead: 'One local Mac app handles recording in any call service and prepares accurate summaries for your team and the client',
  steps: [
    {
      title: 'Record any call and organize folders by account',
      text: 'Start recording in Pisa before joining Zoom, Google Meet, Microsoft Teams, Slack, or any browser call, and keep meetings grouped in client folders. Both your mic and system audio record cleanly on your Mac without adding a bot that alerts security teams.',
    },
    {
      title: 'Save client terms in Dictionary and filter decision-makers',
      text: 'Fix a stakeholder name, SKU, or brand once inside the meeting and save it to Dictionary. The call view displays talk-time balance between the client and the sales rep on discovery or demos, plus one-click filtering by decision-maker.',
    },
    {
      title: 'Copy in one click, export to PDF, or draft follow-ups',
      text: 'Copy the transcript in one click for your CRM, export a formatted document via Share → Transcript as PDF…, or connect an AI agent over local read-only MCP. The agent extracts commitments, timelines, budgets, and objections for your client email.',
    },
    {
      title: 'Recall deal history in seconds',
      text: 'When a prospect returns a month later with new stakeholders on the call, search past terms across your entire library with highlighted snippets. Clicking a match or a <code>pisa://</code> link jumps the waveform player straight to that exact second.',
    },
  ],
  aiSection: {
    title: 'Client follow-ups and deal briefs right after the call',
    lead: 'An AI agent combines Pisa call transcripts with your proposals, account notes, and email templates. Every bullet in the draft maps back to an actual line from the conversation so nothing is invented.',
    tabs: [
      {
        id: 'followup',
        label: 'Client follow-up',
        prompt: 'From today’s demo with Northstar Logistics, draft a follow-up email with key takeaways, next steps, and a separate list of their objections for our solutions engineer.',
        toolTrace: 'pisa · search_meetings "Northstar Logistics" · read_transcript → 39 min',
        answerIntro: 'Draft recap for the client email and an internal list of deal risks:',
        bullets: [
          '<strong>Client email</strong> — confirm a 30-seat pilot starting May 15, sending the standard NDA tomorrow morning, and a technical architecture session on Thursday.',
          '<strong>SLA objection</strong> — the client’s IT director doubts their team can deploy the ERP connector on time without engineering support from us.',
          '<strong>Budget constraint</strong> — procurement can approve Q2 payment only if annual pricing is locked in USD for 12 months.',
        ],
        sources: ['Northstar Logistics Demo · Mark (Client) · 16:40', 'Northstar Logistics Demo · Me · 33:12'],
      },
      {
        id: 'handoff',
        label: 'Account history',
        prompt: 'Pull together every renewal and expansion commitment we made to Vector Plus across the last three calls.',
        toolTrace: 'pisa · search_meetings "Vector Plus" → 3 meetings · read_transcript',
        answerIntro: 'Timeline of terms and promises on the account ahead of your next check-in:',
        bullets: [
          '<strong>Seats and tier</strong> — on the October 14 call, both sides agreed to expand from 40 to 75 seats after the November billing close.',
          '<strong>Promised feature</strong> — solutions engineering confirmed branch-level report exports for the December release, though an exact ship date is still open.',
          '<strong>Support friction</strong> — their department lead asked for faster response times on critical tickets or they will delay renewal.',
        ],
        sources: ['Vector Plus Sync · Oct 14 · Sarah · 09:50', 'Vector Plus Tech Call · Oct 28 · Alex · 22:15'],
      },
    ],
    promptsTitle: 'Ready-to-use prompts for your AI agent',
    prompts: [
      {
        label: 'Fill out the CRM deal record',
        text: 'Read my latest client call through Pisa MCP and structure a CRM note covering client attendees, pain points, stated budget, evaluation criteria, objections, and the next step with a target date.',
      },
      {
        label: 'Draft a post-demo follow-up',
        text: 'Write a concise business follow-up email based on today’s demo in Pisa: what we showed, which questions remain open, and who owns each action before the next meeting. Below the email, list any technical assumptions to verify with engineering.',
      },
      {
        label: 'Prep for a follow-up call',
        text: 'Find all calls with this client in Pisa from the past two months. Summarize what we already promised, where the last call ended, and which open topics need to be raised today.',
      },
    ],
  },
  faq: [
    {
      q: 'Does Pisa work across browser-based and desktop call apps?',
      a: 'Yes. Pisa captures your microphone and Mac system audio directly on macOS 15+ on Apple Silicon Macs (8 GB+ RAM), so it records Zoom, Google Meet, Microsoft Teams, Slack Huddles, and browser calls without per-app plugins.',
    },
    {
      q: 'Do I still need to tell clients that a call is being recorded?',
      a: 'Pisa never joins the call as a visible bot, yet local laws and business etiquette often require participant consent before recording. A quick heads-up at the start of the call clears this up, especially when you note that audio stays locally on your Mac.',
    },
    {
      q: 'How do I keep client names and product terms spelled accurately?',
      a: 'Add key brands, SKUs, and stakeholder names in Settings under Dictionary, or fix a term once across an entire transcript in Term Review. Future calls in English or Russian will use those saved spellings.',
    },
    {
      q: 'Can I verify a disputed price or deadline mentioned weeks ago?',
      a: 'Yes. Cross-meeting search finds matching snippets across your archive, and speaker filtering isolates lines from the buyer or decision-maker. Clicking a match or a pisa:// link cues the waveform player to the exact second, and you can copy the text in one click or export M4A audio.',
    },
  ],
  related: ['project-management-and-analytics', 'managers-and-1on1', 'ai-assistant-mcp'],
};
