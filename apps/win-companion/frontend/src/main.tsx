import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './index.css';
import App from './App';
import { TransferWindow } from './transfer/TransferWindow';
import FloatingDockApp from './dock/FloatingDockApp';
const page = new URLSearchParams(window.location.search).get('view');
const isDockView = page === 'dock';
if (isDockView) {
  document.documentElement.classList.add('sundeck-dock-mode');
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    {isDockView ? <FloatingDockApp /> : page === 'transfer' ? <TransferWindow /> : <App />}
  </StrictMode>,
);
