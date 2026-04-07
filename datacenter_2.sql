-- 本脚本适用于 MySQL 8.0+（使用了表达式默认值特性，如 DEFAULT (DATE_ADD(...))）


-- ============================================================
-- 统一身份与权限管理中心 (IAM) 数据库初始化脚本
-- 数据源优先级: EHR(1) > OA(2) > AD(3) > DINGTALK(4) > MANUAL(5)
-- ============================================================

-- ============================================================
-- 第一组：身份基础 (Identity & Organization)
-- ============================================================

-- 1. 自然人主表 (iam_person)
-- 核心逻辑: 企业的唯一自然人实体，无论正式工还是外包，都在此有一条唯一记录。
CREATE TABLE iam_person (
    person_id          VARCHAR(36)      NOT NULL              COMMENT 'IAM全局唯一ID，UUID',
    employee_no        VARCHAR(32)      NULL                  COMMENT '工号，外包/实习生可为空',
    full_name          VARCHAR(64)      NOT NULL              COMMENT '姓名',
    gender             TINYINT          NULL                  COMMENT '性别: 1=男 2=女 0=未知',
    birth_date         DATE             NULL                  COMMENT '出生日期',
    preferred_lang     VARCHAR(16)      NULL                  COMMENT '首选语言，如zh-CN/en-US',
    avatar_url         VARCHAR(256)     NULL                  COMMENT '人员照片URL，不存文件本身',
    person_type        TINYINT          NOT NULL DEFAULT 1    COMMENT '1=正式 2=外包 3=实习 4=兼职',
    status             TINYINT          NOT NULL DEFAULT 1    COMMENT '1=在职 2=离职 3=停用 4=待入职',
    join_date          DATE             NULL                  COMMENT '入职日期',
    leave_date         DATE             NULL                  COMMENT '离职日期',
    dept_id            BIGINT UNSIGNED  NULL                  COMMENT '所属部门 FK → iam_department',
    job_title          VARCHAR(64)      NULL                  COMMENT '职位名称',
    primary_job        VARCHAR(64)      NULL                  COMMENT '主岗名称',
    secondary_job      VARCHAR(64)      NULL                  COMMENT '副岗名称，最多一个',
    job_level          VARCHAR(32)      NULL                  COMMENT '职务级别，如P6/M2',
    work_location      VARCHAR(64)      NULL                  COMMENT '工作地，如上海/深圳',
    superior_person_id VARCHAR(36)      NULL                  COMMENT '直属上级 FK → iam_person.person_id',
    data_source        VARCHAR(16)      NOT NULL DEFAULT 'EHR' COMMENT '主数据来源: EHR/OA/AD/MANUAL',
    email              VARCHAR(128)     NULL                  COMMENT '企业邮箱',
    mobile_hash        VARCHAR(64)      NULL                  COMMENT '手机号哈希，用于外包唯一性校验',
    office_phone       VARCHAR(32)      NULL                  COMMENT '办公电话',
    ad_account         VARCHAR(64)      NULL                  COMMENT 'AD域账号',
    dingtalk_uid       VARCHAR(64)      NULL                  COMMENT '钉钉用户ID',
    ehr_person_id      VARCHAR(64)      NULL                  COMMENT 'EHR内部ID（与工号不同时填）',
    created_at         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (person_id),
    UNIQUE KEY uk_employee_no  (employee_no),       -- MySQL中多个NULL不违反唯一约束
    UNIQUE KEY uk_ad_account   (ad_account),
    UNIQUE KEY uk_dingtalk_uid (dingtalk_uid),
    KEY idx_status             (status),
    KEY idx_dept_id            (dept_id),
    KEY idx_mobile_hash        (mobile_hash),       -- 无工号时依赖手机号去重
    KEY idx_superior_person_id (superior_person_id),
    KEY idx_work_location      (work_location)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='自然人主表，IAM身份绝对锚点';

-- 2. 统一部门表 (iam_department)
-- 核心逻辑: 无限层级树，融合EHR和钉钉的组织架构。
CREATE TABLE iam_department (
    dept_id          BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    dept_name        VARCHAR(64)      NOT NULL              COMMENT '部门名称',
    parent_id        BIGINT UNSIGNED  NULL                  COMMENT '父部门ID，顶级为NULL',
    dept_path        VARCHAR(512)     NULL                  COMMENT '全路径如/1/3/8/，查子树用',
    dept_level       TINYINT          NOT NULL DEFAULT 1    COMMENT '层级深度，根=1',
    ehr_dept_id      VARCHAR(64)      NULL                  COMMENT 'EHR部门ID',
    dingtalk_dept_id VARCHAR(64)      NULL                  COMMENT '钉钉部门ID',
    status           TINYINT          NOT NULL DEFAULT 1    COMMENT '1=启用 2=停用',
    sort_order       INT              NOT NULL DEFAULT 0    COMMENT '排序权重',
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (dept_id),
    KEY idx_parent_id        (parent_id),
    KEY idx_ehr_dept_id      (ehr_dept_id),
    KEY idx_dingtalk_dept_id (dingtalk_dept_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='统一部门表，归一各类系统的组织树';

-- 3. 外部身份映射表 (iam_identity_mapping)
-- 核心逻辑: 处理无法通过工号匹配的杂牌系统账号，记录UUID映射关系。
CREATE TABLE iam_identity_mapping (
    id               BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    person_id        VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_person',
    source_system    VARCHAR(32)      NOT NULL              COMMENT '来源系统标识，如EHR/AD/CRM',
    external_id      VARCHAR(128)     NOT NULL              COMMENT '该系统中的原始用户ID',
    external_data    JSON             NULL                  COMMENT '原始附加数据，同步时对比用',
    sync_status      TINYINT          NOT NULL DEFAULT 1    COMMENT '1=正常 2=失败 3=待同步',
    last_synced_at   DATETIME         NULL,
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (id),
    UNIQUE KEY uk_source_external (source_system, external_id),
    KEY idx_person_id   (person_id),
    KEY idx_sync_status (sync_status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='外部身份映射表，处理无工号或异构ID的系统';


-- ============================================================
-- 第二组：系统与账号 (Systems & Accounts)
-- ============================================================

-- 4. 应用域表 (iam_system_domain)
-- 核心逻辑: 对下游系统进行顶层业务分类（如：财务域、供应链域）。
CREATE TABLE iam_system_domain (
    domain_id        VARCHAR(36)      NOT NULL              COMMENT '域唯一ID，UUID',
    domain_code      VARCHAR(32)      NOT NULL              COMMENT '域英文缩写，如SCM/FIN/HR',
    domain_name      VARCHAR(64)      NOT NULL              COMMENT '域中文名，如集成供应链',
    owner_dept_id    BIGINT UNSIGNED  NULL                  COMMENT '归属部门 FK → iam_department',
    owner_person_id  VARCHAR(36)      NULL                  COMMENT '域负责人 FK → iam_person',
    status           TINYINT          NOT NULL DEFAULT 1    COMMENT '1=启用 2=停用',
    sort_order       INT              NOT NULL DEFAULT 0,
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (domain_id),
    UNIQUE KEY uk_domain_code (domain_code)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='应用域表，系统的顶层分类';

-- 5. 接入系统表 (iam_system)
-- 核心逻辑: 登记企业内所有需要管控权限的IT系统台账。
CREATE TABLE iam_system (
    system_id          VARCHAR(36)      NOT NULL              COMMENT '系统唯一ID，UUID',
    domain_id          VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_system_domain',
    system_code        VARCHAR(32)      NOT NULL              COMMENT '系统英文缩写，如PURCHASE',
    system_name        VARCHAR(64)      NOT NULL              COMMENT '系统中文名，如采购管理',
    system_category    VARCHAR(32)      NULL                  COMMENT '系统分类：核心业务/办公工具等',
    is_core_system     TINYINT          NOT NULL DEFAULT 0    COMMENT '是否核心系统: 0=否 1=是（离职优先阻断）',
    auth_type          VARCHAR(16)      NOT NULL DEFAULT 'OIDC' COMMENT 'SSO协议: OIDC/SAML/CAS/LDAP',
    sso_enabled        TINYINT          NOT NULL DEFAULT 0    COMMENT '0=未接入SSO 1=已接入',
    permission_model   VARCHAR(8)       NOT NULL DEFAULT 'RBAC' COMMENT '权限模型: RBAC/ABAC/SKIP',
    callback_url       VARCHAR(256)     NULL                  COMMENT 'SSO回调地址',
    owner_dept_id      BIGINT UNSIGNED  NULL                  COMMENT '归属部门 FK → iam_department',
    owner_person_id    VARCHAR(36)      NULL                  COMMENT '系统业务负责人 FK → iam_person',
    engineer_person_id VARCHAR(36)      NULL                  COMMENT '系统技术研发 FK → iam_person',
    system_status      TINYINT          NOT NULL DEFAULT 1    COMMENT '1=运行中 2=下线 3=建设中',
    online_date        DATE             NULL                  COMMENT '上线日期',
    offline_date       DATE             NULL                  COMMENT '下线日期',
    is_global          TINYINT          NOT NULL DEFAULT 0    COMMENT '是否出海: 0=否 1=是',
    i18n_supported     TINYINT          NOT NULL DEFAULT 0    COMMENT '是否支持多语言: 0=否 1=是',
    lang_requirement   VARCHAR(128)     NULL                  COMMENT '语言要求，如zh-CN/en-US',
    deploy_type        VARCHAR(16)      NULL                  COMMENT '部署方式: CLOUD/IDC/HYBRID',
    is_containerized   TINYINT          NOT NULL DEFAULT 0    COMMENT '是否容器化: 0=否 1=是',
    remark             VARCHAR(256)     NULL,
    created_at         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at         DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (system_id),
    UNIQUE KEY uk_system_code  (system_code),
    KEY idx_domain_id          (domain_id),
    KEY idx_sso_enabled        (sso_enabled),
    KEY idx_is_core_system     (is_core_system),
    KEY idx_system_status      (system_status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='接入系统表，企业的IT应用资产台账';

-- 6. 统一账号表 (iam_account)
-- 核心逻辑: 一个人在某个系统里具体的登录凭证，支持到期自动回收（如外包期满）。
CREATE TABLE iam_account (
    account_id       BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    person_id        VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_person',
    system_id        VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_system',
    account_name     VARCHAR(128)     NOT NULL              COMMENT '在该系统中的登录账号名',
    account_type     TINYINT          NOT NULL DEFAULT 1    COMMENT '1=主账号 2=服务账号 3=临时账号',
    account_status   TINYINT          NOT NULL DEFAULT 1    COMMENT '1=正常 2=停用 3=锁定 4=已删除',
    expire_date      DATE             NULL                  COMMENT '账号到期日，所有人员默认180天，到期走续期流程',
    created_by_event BIGINT UNSIGNED  NULL                  COMMENT 'FK → iam_person_lifecycle.id（哪个事件触发创建的）',
    last_login_at    DATETIME         NULL                  COMMENT '最后登录时间',
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (account_id),
    UNIQUE KEY uk_system_account (system_id, account_name),
    KEY idx_person_id      (person_id),
    KEY idx_account_status (account_status),
    KEY idx_expire_date    (expire_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='统一账号表，记录自然人在各系统的实际账号状态';

-- 7. 人员生命周期事件表 (iam_person_lifecycle)
-- 核心逻辑: 记录入离调转，是触发下游账号/权限自动化分配和回收的“发动机”。
CREATE TABLE iam_person_lifecycle (
    id                  BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    person_id           VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_person',
    event_type          VARCHAR(32)      NOT NULL              COMMENT 'ONBOARD/OFFBOARD/TRANSFER/ROLE_CHANGE',
    from_status         TINYINT          NULL                  COMMENT '变更前人员状态',
    to_status           TINYINT          NULL                  COMMENT '变更后人员状态',
    from_dept_id        BIGINT UNSIGNED  NULL                  COMMENT '调岗前部门',
    to_dept_id          BIGINT UNSIGNED  NULL                  COMMENT '调岗后部门',
    effective_date      DATE             NOT NULL              COMMENT '事件生效日期',
    source_system       VARCHAR(32)      NOT NULL DEFAULT 'EHR' COMMENT '事件来源: EHR/OA/MANUAL',
    source_workorder_id BIGINT UNSIGNED  NULL                  COMMENT 'FK → iam_workorder.id，工单触发时关联',
    operator_id         VARCHAR(36)      NULL                  COMMENT '操作人person_id，系统触发时为NULL',
    remark              VARCHAR(256)     NULL,
    processed           TINYINT          NOT NULL DEFAULT 0    COMMENT '0=待处理 1=已处理 2=处理失败',
    expire_at           DATETIME         NULL                  COMMENT '事件过期时间，默认创建后180天自动失效',
    created_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    
    PRIMARY KEY (id),
    KEY idx_person_id      (person_id),
    KEY idx_event_type     (event_type),
    KEY idx_effective_date (effective_date),
    KEY idx_processed      (processed),
    KEY idx_expire_at      (expire_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='人员生命周期事件表，账号权限自动化引擎的驱动源';


-- ============================================================
-- 第三组：权限模型 (Roles & Permissions - RBAC/ABAC)
-- ============================================================

-- 8. 角色定义表 (iam_role)
-- 核心逻辑: 基于具体系统隔离的业务角色（如“财务系统”的“核算员”）。
CREATE TABLE iam_role (
    role_id          BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    system_id        VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_system，角色归属哪个系统',
    role_code        VARCHAR(64)      NOT NULL              COMMENT '角色英文标识，如FINANCE_ADMIN',
    role_name        VARCHAR(64)      NOT NULL              COMMENT '角色中文名',
    role_type        TINYINT          NOT NULL DEFAULT 1    COMMENT '1=业务角色 2=系统管理 3=数据角色',
    description      VARCHAR(256)     NULL,
    status           TINYINT          NOT NULL DEFAULT 1    COMMENT '1=启用 2=停用',
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (role_id),
    UNIQUE KEY uk_system_role_code (system_id, role_code),
    KEY idx_system_id (system_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='角色表，记录归属各个系统的业务角色';

-- 9. 权限点定义表 (iam_permission)
-- 核心逻辑: 最细粒度的权限资源定义，支持附带ABAC条件判断。
CREATE TABLE iam_permission (
    permission_id    BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    system_id        VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_system',
    permission_code  VARCHAR(128)     NOT NULL              COMMENT '权限标识，如finance:report:read',
    permission_name  VARCHAR(64)      NOT NULL              COMMENT '权限中文名',
    resource_type    VARCHAR(32)      NULL                  COMMENT '资源类型，如MENU/API/DATA',
    action           VARCHAR(32)      NULL                  COMMENT '操作，如READ/WRITE/DELETE',
    abac_condition   JSON             NULL                  COMMENT 'ABAC条件表达式，RBAC则为NULL',
    status           TINYINT          NOT NULL DEFAULT 1,
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    
    PRIMARY KEY (permission_id),
    UNIQUE KEY uk_system_perm_code (system_id, permission_code),
    KEY idx_system_id (system_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='权限点表，记录各系统最细粒度的API/按钮权限';

-- 10. 角色-权限关联表 (iam_role_permission)
-- 核心逻辑: 定义角色拥有哪些权限点。
CREATE TABLE iam_role_permission (
    id               BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    role_id          BIGINT UNSIGNED  NOT NULL              COMMENT 'FK → iam_role',
    permission_id    BIGINT UNSIGNED  NOT NULL              COMMENT 'FK → iam_permission',
    granted_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    granted_by       VARCHAR(36)      NULL                  COMMENT '授权人person_id',
    
    PRIMARY KEY (id),
    UNIQUE KEY uk_role_perm (role_id, permission_id),
    KEY idx_permission_id   (permission_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='角色权限关联表，定义角色包含的权限点';

-- 11. 人员-角色授权表 (iam_person_role)
-- 核心逻辑: 将角色授予具体人员，支持限期授权（如借调、代班临时权限）。
CREATE TABLE iam_person_role (
    id                  BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    person_id           VARCHAR(36)      NOT NULL              COMMENT 'FK → iam_person',
    role_id             BIGINT UNSIGNED  NOT NULL              COMMENT 'FK → iam_role',
    system_id           VARCHAR(36)      NOT NULL              COMMENT '冗余，方便按系统查某人所有角色',
    granted_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    granted_by          VARCHAR(36)      NULL                  COMMENT '授权操作人person_id',
    expire_at           DATETIME         NULL                  COMMENT '授权到期时间，所有人员默认180天',
    source_workorder_id BIGINT UNSIGNED  NULL                  COMMENT '引发此授权的工单 FK → iam_workorder.id',
    status              TINYINT          NOT NULL DEFAULT 1    COMMENT '1=有效 2=已撤销 3=已过期',
    
    PRIMARY KEY (id),
    UNIQUE KEY uk_person_system_role (person_id, system_id, role_id), -- 三联唯一，防止同系统重复赋权
    KEY idx_system_id  (system_id),
    KEY idx_expire_at  (expire_at),
    KEY idx_status     (status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='人员角色授权表，记录谁在哪个系统拥有什么角色';


-- ============================================================
-- 第四组：工单与审计流转 (Workflows & Audit)
-- ============================================================

-- 12. 不可变审计日志表 (iam_audit_log)
-- 核心逻辑: 核心操作只写不改，保留前后快照，支持到期自动清理防爆盘。
CREATE TABLE iam_audit_log (
    id               BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    operator_id      VARCHAR(36)      NULL                  COMMENT '操作人person_id，系统操作为NULL',
    operator_name    VARCHAR(64)      NULL                  COMMENT '姓名冗余，防人员注销后查不到',
    target_type      VARCHAR(32)      NOT NULL              COMMENT '对象: PERSON/ACCOUNT/ROLE/PERMISSION/SYSTEM',
    target_id        VARCHAR(64)      NOT NULL              COMMENT '操作对象实体ID',
    action           VARCHAR(64)      NOT NULL              COMMENT '动作: CREATE/UPDATE/GRANT/REVOKE等',
    before_snapshot  JSON             NULL                  COMMENT '操作前数据快照',
    after_snapshot   JSON             NULL                  COMMENT '操作后数据快照',
    source_system    VARCHAR(32)      NULL                  COMMENT '操作发起的系统来源',
    source_ip        VARCHAR(45)      NULL,
    request_id       VARCHAR(64)      NULL                  COMMENT '链路追踪请求ID',
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expire_at        DATETIME         NOT NULL DEFAULT (DATE_ADD(NOW(), INTERVAL 180 DAY)) COMMENT '日志过期时间(默认180天自动清理)',
    
    PRIMARY KEY (id),
    KEY idx_operator_id (operator_id),
    KEY idx_target      (target_type, target_id),
    KEY idx_action      (action),
    KEY idx_created_at  (created_at),
    KEY idx_expire_at   (expire_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='系统全局审计日志表，核心数据只写不改';

-- 13. IAM 申请工单主表 (iam_workorder)
-- 核心逻辑: 承接从OA系统推送过来的账号/权限申请审批单头信息。
CREATE TABLE iam_workorder (
    id                    BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    workorder_no          VARCHAR(64)      NOT NULL              COMMENT 'OA系统工单编号，唯一',
    applicant_person_id   VARCHAR(36)      NULL                  COMMENT '申请人 FK → iam_person',
    applicant_name        VARCHAR(64)      NOT NULL              COMMENT '申请人姓名',
    applicant_emp_no      VARCHAR(32)      NULL                  COMMENT '申请人工号',
    applicant_dept_id     BIGINT UNSIGNED  NULL                  COMMENT '申请人部门 FK → iam_department',
    applicant_mobile      VARCHAR(64)      NULL                  COMMENT '申请人手机号（脱敏）',
    person_type           TINYINT          NOT NULL DEFAULT 1    COMMENT '人员类型: 1=员工 2=外包',
    actual_user_person_id VARCHAR(36)      NULL                  COMMENT '实际使用人 FK → iam_person',
    actual_user_name      VARCHAR(64)      NULL                  COMMENT '实际使用人姓名',
    actual_user_mobile    VARCHAR(64)      NULL                  COMMENT '实际使用人手机号',
    superior_person_id    VARCHAR(36)      NULL                  COMMENT '直属上级 FK → iam_person',
    use_start_date        DATE             NULL                  COMMENT '使用开始日期',
    use_end_date          DATE             NULL                  COMMENT '使用截止日期，NULL=永久',
    approval_status       TINYINT          NOT NULL DEFAULT 0    COMMENT '0=待审批 1=审批中 2=已通过 3=已拒绝 4=已撤回',
    approved_at           DATETIME         NULL                  COMMENT '最终审批完成时间',
    approval_url          VARCHAR(512)     NULL                  COMMENT 'OA审批流链接，支持一键跳转',
    process_status        TINYINT          NOT NULL DEFAULT 0    COMMENT 'IAM中台处理状态: 0=待处理 1=处理中 2=已完成 3=失败',
    process_error         VARCHAR(512)     NULL                  COMMENT '处理失败原因',
    lifecycle_event_id    BIGINT UNSIGNED  NULL                  COMMENT '关联产生的生命周期事件ID',
    raw_content           JSON             NOT NULL              COMMENT 'OA推送的原始完整工单数据报文兜底',
    need_desc             VARCHAR(512)     NULL                  COMMENT '用户填写的需求说明',
    submitted_at          DATETIME         NOT NULL              COMMENT '提交时间',
    created_at            DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at            DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    
    PRIMARY KEY (id),
    UNIQUE KEY uk_workorder_no        (workorder_no),
    KEY idx_applicant_person_id       (applicant_person_id),
    KEY idx_actual_user_person_id     (actual_user_person_id),
    KEY idx_approval_status           (approval_status),
    KEY idx_process_status            (process_status),
    KEY idx_use_end_date              (use_end_date)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='权限申请工单主表，一张OA申请单一条记录';

-- 14. IAM 工单明细子表 (iam_workorder_item)
-- 核心逻辑: 拆解工单，一个工单可能同时申请访问采购系统、财务系统等多个系统。
CREATE TABLE iam_workorder_item (
    id                  BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    workorder_id        BIGINT UNSIGNED  NOT NULL              COMMENT 'FK → iam_workorder.id',
    system_id           VARCHAR(36)      NOT NULL              COMMENT '申请接入的系统 FK → iam_system',
    apply_type          TINYINT          NULL                  COMMENT '申请类型: 1=账号新增 2=权限修改 3=账号注销，允许为空',
    apply_type_remark   VARCHAR(128)     NULL                  COMMENT '申请类型人工补充说明',
    role_id             BIGINT UNSIGNED  NULL                  COMMENT '申请的角色 FK → iam_role',
    role_name           VARCHAR(64)      NULL                  COMMENT '角色名称冗余存储',
    item_status         TINYINT          NOT NULL DEFAULT 0    COMMENT '明细执行状态: 0=待执行 1=执行中 2=已完成 3=失败',
    item_error          VARCHAR(256)     NULL                  COMMENT '该条目独立执行的失败原因',
    account_id          BIGINT UNSIGNED  NULL                  COMMENT '执行完毕后绑定的账号 FK → iam_account.id',
    executed_at         DATETIME         NULL                  COMMENT '执行完成时间',
    created_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    
    PRIMARY KEY (id),
    KEY idx_workorder_id  (workorder_id),
    KEY idx_system_id     (system_id),
    KEY idx_role_id       (role_id),
    KEY idx_item_status   (item_status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='工单申请明细表，将工单按目标系统拆分为多条执行流';

-- 15. 工单权限差异调整表 (iam_workorder_item_permission)
-- 核心逻辑: 处理“特殊情况”。一般赋权只给角色即可，此表记录在标准角色之外，特批增加或削减的个别权限点。
CREATE TABLE iam_workorder_item_permission (
    id                  BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
    item_id             BIGINT UNSIGNED  NOT NULL              COMMENT 'FK → iam_workorder_item.id',
    permission_id       BIGINT UNSIGNED  NOT NULL              COMMENT '特批变动的权限点 FK → iam_permission.id',
    permission_name     VARCHAR(64)      NULL                  COMMENT '权限名称冗余',
    permission_category TINYINT          NOT NULL DEFAULT 1    COMMENT '1=功能权限(按钮/菜单) 2=数据权限',
    adjust_type         TINYINT          NOT NULL DEFAULT 1    COMMENT '调整方向: 1=在角色基础上增补 2=在角色基础上去除',
    remark              VARCHAR(128)     NULL                  COMMENT '特批调整的原因',
    created_at          DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    
    PRIMARY KEY (id),
    UNIQUE KEY uk_item_permission     (item_id, permission_id),
    KEY idx_item_id                   (item_id),
    KEY idx_permission_category       (permission_category)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='工单权限微调表，记录脱离标准角色之外的特殊赋权增减差异';