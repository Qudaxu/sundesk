import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './index.css';
import App from './App';
import FloatingDockApp from './dock/FloatingDockApp';

const isDockView = new URLSearchParams(window.location.search).get('view') === 'dock';
if (isDockView) {
  document.documentElement.classList.add('sundeck-dock-mode');
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    {isDockView ? <FloatingDockApp /> : <App />}
  </StrictMode>,
);
