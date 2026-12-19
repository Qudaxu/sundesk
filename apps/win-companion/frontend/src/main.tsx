import { StrictMode, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { MotionConfig, MotionGlobalConfig } from 'motion/react';
import './index.css';
import App from './App';
import { TransferWindow } from './transfer/TransferWindow';
import FloatingDockApp from './dock/FloatingDockApp';

const page = new URLSearchParams(window.location.search).get('view');
const isDockView = page === 'dock';
if (isDockView) {
  document.documentElement.classList.add('sundeck-dock-mode');
}

function isInstantMotion(): boolean {
  return document.documentElement.dataset.toneMotion === 'instant';
}
MotionGlobalConfig.skipAnimations = isInstantMotion();

function Root() {
  const [instant, setInstant] = useState(isInstantMotion);

  useEffect(() => {
    const sync = () => {
      const next = isInstantMotion();
      MotionGlobalConfig.skipAnimations = next;
      setInstant(next);
    };
    sync();
    const observer = new MutationObserver(sync);
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-tone-motion'],
    });
    return () => observer.disconnect();
  }, []);

  return (
    <MotionConfig reducedMotion={instant ? 'always' : 'user'}>
      {isDockView ? <FloatingDockApp /> : page === 'transfer' ? <TransferWindow /> : <App />}
    </MotionConfig>
  );
}

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <Root />
  </StrictMode>,
);
