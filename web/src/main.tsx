import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { ThemeProvider } from "./theme";
import { FeedbackProvider } from "./components/Feedback";
import "./styles.css";
import "./styles-login.css";
import "./styles-schedule.css";
import "./styles-features.css";
import "./styles-academic.css";
import "./styles-settings.css";
import "./styles-connections.css";
import "./styles-sketch.css";

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <ThemeProvider>
      <FeedbackProvider>
        <App />
      </FeedbackProvider>
    </ThemeProvider>
  </React.StrictMode>,
);
