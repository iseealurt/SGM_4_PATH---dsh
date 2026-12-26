function test_gpu_validate()
thisDir=fileparts(mfilename('fullpath')); addpath(fullfile(thisDir,'..','..','..','..','..','..','Verification_model')); addpath(thisDir);
ACC=fullfile(thisDir,'..','..','sim','reports','acceptance_v0p17','matlab_stereoparams_rect_lut');
L=imread(fullfile(ACC,'rect_left_gray.png')); R=imread(fullfile(ACC,'rect_right_gray.png'));
cfg=struct('H',480,'W',640,'D',64,'P1',3,'P2',24,'INVALID',48,'conf_thresh',8,'backend_cfg',3,'fill_max_dist',0,'sub_frac_bits',4);
tic; C5L=census_gen(L,2); C5R=census_gen(R,2); tc=toc;
fprintf('CPU census5: %.3fs\n',tc);
tic; Ccpu=double(cost_hybrid(C5L,C5R,L,R,cfg,'ad',0.8,24)); tcc=toc;
fprintf('CPU AD-Census cost: %.3fs\n',tcc);
tic; [Cgpu,tcg]=ad_census_cost_gpu(C5L,C5R,L,R,cfg,0.8,24); CgpuG=gather(Cgpu); tg=gather(tcg);
fprintf('GPU AD-Census cost: %.3fs diff=%d\n',tg,max(abs(Ccpu(:)-double(CgpuG(:)))));
% SGM CPU/GPU fixed P2
tic; [dcpu,Scpu]=sgm_4path_ref(Ccpu,cfg); tsc=toc;
tic; [dgpu,Sgpu,tsg]=sgm_4path_gpu(CgpuG,cfg); dg=gather(dgpu); tg2=gather(tsg);
fprintf('CPU SGM P2=24: %.3fs  GPU SGM: %.3fs  speedup=%.2fx  dispdiff=%d Ssumdiff=%d\n',tsc,tg2,tsc/tg2,max(abs(double(dcpu(:))-double(dg(:)))),max(abs(double(Scpu(:))-double(gather(Sgpu(:))))));
% backend timing
tic; rcpu=sgm_backend_ref(Scpu,cfg); tb=toc; fprintf('CPU backend: %.3fs\n',tb);
% P2=64 GPU vs CPU
cfgf=cfg; cfgf.P2=64; tic; [d64c,S64c]=sgm_4path_ref(Ccpu,cfgf); t64c=toc; tic; [d64g,S64g,t64g]=sgm_4path_gpu(CgpuG,cfgf); d64=gather(d64g); tg64=gather(t64g);
fprintf('CPU SGM P2=64: %.3fs  GPU: %.3fs speedup=%.2fx dispdiff=%d\n',t64c,tg64,t64c/tg64,max(abs(double(d64c(:))-double(d64(:)))));
% adaptive P2map low64 high96 GPU vs CPU (use S from image)
G=im2double(L); Gs=imgaussfilt(G,2.0); G2=imgaussfilt(G.^2,2.0); S=sqrt(max(G2-Gs.^2,0)); P2map=64+32*double(S<0.015);
cfgm=cfg; cfgm.use_map=true; cfgm.use_edge=false; cfgm.P2map=P2map; tic; [dmc,Smc]=sgm_4path_ref_p2(Ccpu,cfgm); tmc=toc; tic; [dmg,~,tmg]=sgm_4path_gpu(CgpuG,cfgm); dmg=gather(dmg); tmg=gather(tmg);
fprintf('CPU SGM P2map low64->96: %.3fs  GPU: %.3fs speedup=%.2fx dispdiff=%d\n',tmc,tmg,tmc/tmg,max(abs(double(dmc(:))-double(dmg(:)))));
end