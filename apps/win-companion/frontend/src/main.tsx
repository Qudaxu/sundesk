import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import './index.css';
import App from './App';
import { TransferWindow } from './transfer/TransferWindow';
import FloatingDockApp from './dock/FloatingDockApp';
import { containsDraggedFiles } from './dock/dockHelpers';

// Keep native file drops inside SunDeck's own transfer flow, including drops
// on page margins or history rows that have no upload handler.
const preventBrowserFileDrop = (event: DragEvent) => {
  if (containsDraggedFiles(event.dataTransfer)) event.preventDefault();
};
document.addEventListener('dragover', preventBrowserFileDrop, true);
document.addEventListener('drop', preventBrowserFileDrop, true);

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
