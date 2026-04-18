export default function Portal() {
  return (
    <>
      {/* Header */}
      <header className="c-header">
        <span className="c-header__logo">CMS Portal</span>
        <nav className="c-header__nav">
          <a href="#">Home</a>
          <a href="#">Resources</a>
          <a href="#">Policies</a>
          <a href="#">IT Support</a>
          <a href="#">Contact</a>
        </nav>
      </header>

      {/* Hero */}
      <section className="c-hero">
        <h1>Welcome to the CMS Portal</h1>
        <p>
          Your central hub for policies, guidance, resources, and internal tools.
          Use the assistant in the bottom-right corner for help.
        </p>
      </section>

      {/* Main Content */}
      <div className="l-container">
        {/* Quick Links */}
        <h2 className="c-feature-section-title">Quick Links</h2>
        <div className="c-quick-links">
          <a href="#" className="c-quick-link">📋 Submit a Request</a>
          <a href="#" className="c-quick-link">📅 Schedule a Meeting</a>
          <a href="#" className="c-quick-link">📖 Employee Handbook</a>
          <a href="#" className="c-quick-link">🔑 Password Reset</a>
          <a href="#" className="c-quick-link">💰 Travel &amp; Expense</a>
          <a href="#" className="c-quick-link">🏥 Benefits Portal</a>
        </div>

        {/* Announcements */}
        <h2 className="c-feature-section-title">Announcements</h2>
        <div className="c-announcements">
          <div className="c-announcement-item">
            <span className="date">April 10, 2026</span>
            <h4>New AI-Powered Assistant Now Available</h4>
            <p>
              We're excited to introduce the CMS Assistant — your AI-powered helper
              for finding policies, guidance documents, and answers to common questions.
              Click the chat icon in the bottom-right corner to try it.
            </p>
          </div>
          <div className="c-announcement-item">
            <span className="date">April 1, 2026</span>
            <h4>FY26 Q3 All-Hands — Thursday at 2 PM ET</h4>
            <p>
              Join the leadership team for a review of Q3 results and Q4 priorities.
              Virtual attendees can join via Teams.
            </p>
          </div>
          <div className="c-announcement-item">
            <span className="date">March 28, 2026</span>
            <h4>Updated Security Policies</h4>
            <p>
              Revised security policies are now in effect. Key changes include
              updated MFA requirements and new device management standards.
              Please review the full document on the Policies page.
            </p>
          </div>
        </div>

        {/* Feature Cards */}
        <h2 className="c-feature-section-title">Popular Resources</h2>
        <div className="c-feature-section--three-grid">
          <div className="c-card">
            <h3>Security Guidelines</h3>
            <p>
              Review the latest cybersecurity policies including MFA requirements,
              phishing awareness, and device management standards.
            </p>
            <div className="meta">Last updated: March 20, 2026 · IT Security</div>
          </div>
          <div className="c-card">
            <h3>Onboarding Checklist</h3>
            <p>
              New employee? Follow this step-by-step checklist to set up your
              accounts, complete required training, and meet your team.
            </p>
            <div className="meta">Last updated: February 15, 2026 · HR</div>
          </div>
          <div className="c-card">
            <h3>Cloud Architecture Standards</h3>
            <p>
              Reference architecture guidance for cloud workloads including naming
              conventions, networking patterns, and cost governance.
            </p>
            <div className="meta">Last updated: March 18, 2026 · Cloud CoE</div>
          </div>
          <div className="c-card">
            <h3>Procurement Process</h3>
            <p>
              How to submit purchase requests, vendor onboarding requirements,
              approval workflows, and contract templates.
            </p>
            <div className="meta">Last updated: February 28, 2026 · Finance</div>
          </div>
          <div className="c-card">
            <h3>Benefits &amp; Wellness</h3>
            <p>
              Explore health plan options, retirement matching details, wellness
              program perks, and annual enrollment deadlines.
            </p>
            <div className="meta">Last updated: January 10, 2026 · HR</div>
          </div>
          <div className="c-card">
            <h3>Training Catalog</h3>
            <p>
              Browse available courses, certifications, and learning paths.
              Includes both self-paced and instructor-led options.
            </p>
            <div className="meta">Last updated: March 5, 2026 · Learning &amp; Development</div>
          </div>
        </div>
      </div>

      {/* Footer */}
      <footer className="c-footer">
        © 2026 CMS — Internal Use Only
      </footer>
    </>
  );
}
