import {
  deleteAgcCert,
  oauthRefresh,
  signOutAccount,
} from "../api";
import { loadAgcCloudData } from "../services/installFlow";
import { applySessionSummary, requestRender, state } from "../state";
import { showToast } from "../ui/widgets";
import { escapeHtml } from "../utils/format";
import { runHdcSyncOrInstall } from "./bootstrapView";

export function renderAccountModals(): string {
  const dc = state.pendingDeleteCert;
  const deleteCertBody = dc
    ? (() => {
        const hasLocalKey = Boolean(dc.canDirectUse || dc.paired);
        return `
          <div style="font-size:16px;font-weight:800;color:var(--red)">⚠️ 确认删除云端调试证书</div>
          <div style="font-size:12.5px;color:var(--text-2);line-height:1.55;">
            即将从华为 AGC 释放证书 <strong>${escapeHtml(dc.certName || dc.id)}</strong>（到期 ${escapeHtml(dc.expireTime || "-")}，状态：${hasLocalKey ? "已关联本机私钥" : "无本机私钥"}）。
          </div>
          <div style="padding:10px 12px;border-radius:8px;background:rgba(59,130,246,0.08);border:1px solid rgba(59,130,246,0.24);font-size:12px;color:var(--text-1);line-height:1.6;">
            <div>• 释放后立即腾出 1 个 AGC 调试槽位（单账号上限 3 个）；</div>
            <div>• 同一华为账号下更换调试证书覆盖安装<strong>不会清除应用数据</strong>；</div>
            <div>• 如删除的是当前生效证书，下次签名时方舟坞将按 DevEco 模式自动创建 1 张新调试证书。</div>
          </div>
          <div style="display:flex;justify-content:flex-end;gap:8px;">
            <button class="btn btn-secondary btn-sm" data-close-modal ${state.busyCerts ? "disabled" : ""}>取消</button>
            <button class="btn btn-danger btn-sm" id="btnConfirmDeleteCert" ${state.busyCerts ? "disabled" : ""}>${state.busyCerts ? "删除中…" : "确认删除"}</button>
          </div>
        `;
      })()
    : "";

  const target = state.installArkDockTarget;
  const ver = state.bundledMobile.versionName || "2.0.0";

  return `
    <div class="modal-backdrop ${state.activeModal === "upgrade" ? "open" : ""}" data-modal-backdrop>
      <div class="modal-box">
        <div style="font-size:16px;font-weight:800">复核实名状态与 365 天签名资格</div>
        <p style="font-size:12.5px;color:var(--text-2);line-height:1.55;">
          在华为开发者联盟完成个人实名认证后，点击下方按钮将向华为 AGC 刷新会话与证书池。若已升档为 365 天，后续续签与重签会自动复用本地 <code>.p12</code> 私钥，无需卸载重装。
        </p>
        <div style="display:flex;justify-content:flex-end;gap:8px;">
          <button class="btn btn-secondary btn-sm" data-close-modal ${state.busyOAuth ? "disabled" : ""}>稍后再说</button>
          <button class="btn btn-primary btn-sm" id="btnConfirmUpgrade365" ${state.busyOAuth ? "disabled" : ""}>${state.busyOAuth ? "正在向 AGC 校验…" : "刷新 AGC 实名状态"}</button>
        </div>
      </div>
    </div>

    <div class="modal-backdrop ${state.activeModal === "signOut" ? "open" : ""}" data-modal-backdrop>
      <div class="modal-box">
        <div style="font-size:16px;font-weight:800">注销当前华为开发者账号</div>
        <div class="choice-card safe">
          <div style="font-size:13px;font-weight:700;color:var(--brand)">方式 1 · 仅退出登录，保留本地 .p12 私钥（推荐）</div>
          <div style="font-size:11.5px;color:var(--text-2)">下次重新登录同一账号时，按 SHA-256 自动配对云端证书，不额外消耗 3 槽位配额。</div>
          <button class="btn btn-primary btn-sm" id="btnSignOutKeep">退出登录（保留私钥）</button>
        </div>
        <div class="choice-card">
          <div style="font-size:13px;font-weight:700;color:var(--red)">方式 2 · 彻底抹除该账号目录（含 .p12 与会话）</div>
          <div style="font-size:11.5px;color:var(--text-2)">仅在公共设备或不再使用该账号时选择，下次登录需重新申请云端证书。</div>
          <div style="display:flex;justify-content:flex-end;gap:8px;">
            <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
            <button class="btn btn-danger btn-sm" id="btnSignOutWipe">彻底抹除本地凭据</button>
          </div>
        </div>
      </div>
    </div>

    <div class="modal-backdrop ${state.activeModal === "deleteCert" ? "open" : ""}" data-modal-backdrop>
      <div class="modal-box">${deleteCertBody}</div>
    </div>

    <div class="modal-backdrop ${state.activeModal === "installArkDock" && target ? "open" : ""}" data-modal-backdrop>
      ${target ? `
        <div class="modal-box">
          <div style="font-size:15.5px;font-weight:700;color:var(--text-1);">首次安装 ArkDock v${escapeHtml(ver)}</div>
          <div style="font-size:12.5px;color:var(--text-2);line-height:1.55;">
            使用当前电脑的华为调试证书签名并安装 <code class="mono">dev.arkdock.app</code> 到 <strong>${escapeHtml(target.model)}</strong>，同时写入设备专属 <code class="mono">lanPairKey</code>。
          </div>
          <label class="check-card">
            <input type="checkbox" id="chkInstallSyncCreds" ${target.syncCreds ? "checked" : ""} style="margin-top:3px;" />
            <div>
              <div style="font-weight:600;font-size:13px;color:var(--text-1);">同时同步当前华为账号与调试证书给手机（推荐）</div>
              <div class="row-sub" style="margin-top:3px;line-height:1.5;">同步后手机可脱离电脑独立续签调试证书并自行升级 ArkDock。日常同步不再覆写手机端账号。</div>
            </div>
          </label>
          ${!target.syncCreds ? `
            <div class="warn-note">
              未勾选时，手机可单独登录其他华为账号安装普通应用；但因签名证书不一致，手机端将无法直接续签或覆盖升级 ArkDock 自身，后续升级需连接电脑。
            </div>
          ` : ""}
          <div style="display:flex;justify-content:flex-end;gap:8px;">
            <button class="btn btn-secondary btn-sm" data-close-modal>取消</button>
            <button class="btn btn-primary btn-sm" id="btnConfirmInstallArkDock" ${state.busyBootstrap ? "disabled" : ""}>开始签名安装</button>
          </div>
        </div>
      ` : ""}
    </div>
  `;
}

export function bindAccountModalEvents(): void {
  document.getElementById("btnConfirmUpgrade365")?.addEventListener("click", async () => {
    if (state.busyOAuth) return;
    state.busyOAuth = true;
    requestRender();
    try {
      const session = await oauthRefresh();
      applySessionSummary(session);
      await loadAgcCloudData(true);
      state.activeModal = null;
      if (session.realName || session.certValidDays >= 180) {
        showToast(`已从 AGC 校验通过：当前账号支持长周期签名（${session.certValidDays > 0 ? `${session.certValidDays} 天` : "365 天"}）`);
      } else {
        showToast("已刷新 AGC 会话，云端仍显示短周期（14 天），请确认华为开发者实名认证已生效后再试");
      }
    } catch (e) {
      showToast(`校验 AGC 实名状态失败：${String(e)}`);
    } finally {
      state.busyOAuth = false;
      requestRender();
    }
  });

  document.getElementById("btnSignOutKeep")?.addEventListener("click", async () => {
    try {
      applySessionSummary(await signOutAccount(false));
      state.certs = [];
      state.debugCertCount = 0;
      state.agcDevices = [];
      state.activeModal = null;
      requestRender();
      showToast("已退出登录，本地 .p12 私钥已安全保留");
    } catch (e) {
      showToast(`退出登录失败：${String(e)}`);
    }
  });

  document.getElementById("btnSignOutWipe")?.addEventListener("click", async () => {
    try {
      applySessionSummary(await signOutAccount(true));
      state.certs = [];
      state.debugCertCount = 0;
      state.agcDevices = [];
      state.activeModal = null;
      requestRender();
      showToast("已彻底抹除本机华为会话与 .p12/.cer 凭据");
    } catch (e) {
      showToast(`抹除凭据失败：${String(e)}`);
    }
  });

  document.getElementById("btnConfirmDeleteCert")?.addEventListener("click", async () => {
    const target = state.pendingDeleteCert;
    if (!target || state.busyCerts) return;
    state.busyCerts = true;
    requestRender();
    try {
      const res = await deleteAgcCert(target.id);
      state.certs = res.certs;
      state.debugCertCount = res.debugCertCount;
      state.maxDebugCerts = res.maxDebugCerts || 3;
      state.pendingDeleteCert = null;
      state.activeModal = null;
      showToast(`已释放云端证书槽位（当前调试槽位 ${state.debugCertCount}/${state.maxDebugCerts}）`);
    } catch (e) {
      showToast(`释放云端证书失败：${String(e)}`);
    } finally {
      state.busyCerts = false;
      requestRender();
    }
  });

  document.getElementById("chkInstallSyncCreds")?.addEventListener("change", (e) => {
    if (state.installArkDockTarget) {
      state.installArkDockTarget.syncCreds = (e.target as HTMLInputElement).checked;
      requestRender();
    }
  });

  document.getElementById("btnConfirmInstallArkDock")?.addEventListener("click", async () => {
    const target = state.installArkDockTarget;
    if (!target || state.busyBootstrap) return;
    state.activeModal = null;
    state.installArkDockTarget = null;
    requestRender();
    await runHdcSyncOrInstall({
      udid: target.udid,
      connectKey: target.connectKey || undefined,
      syncCredentials: target.syncCreds,
      forceInstallApp: true,
      taskLabel: `首次安装 ArkDock v${state.bundledMobile.versionName || "2.0.0"}…`,
    });
  });
}
