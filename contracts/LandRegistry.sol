// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title LandLedger Registry
/// @notice Academic/testnet land registry. Personal data must never be stored on-chain.
contract LandRegistry {
    enum Role { NONE, REGISTRAR, REVENUE, BANK, COURT, ADMIN }
    enum LandStatus { NONE, AVAILABLE, SALE_PENDING, MORTGAGED, DISPUTED, FROZEN }
    enum SaleStatus { NONE, INITIATED, BUYER_ACCEPTED, OWNER_CONSENTED, READY_FOR_REGISTRAR, COMPLETED, CANCELLED }

    struct Land {
        string recordHash;          // salted hash of the off-chain record; never put documents/PII here
        bytes32 ownerRefHash;        // salted/pseudonymous owner reference
        LandStatus status;
        bool exists;
        bool lienActive;
        bool disputeActive;
        bool frozen;
        uint64 registeredAt;
        uint64 updatedAt;
    }

    struct Sale {
        bytes32 buyerRefHash;
        address initiatedBy;
        address expectedBuyerWallet;
        address buyerWallet;
        SaleStatus status;
        uint64 createdAt;
        uint64 updatedAt;
        bool revenueConfirmed;
    }

    struct AuditEntry {
        bytes32 action;
        address actor;
        bytes32 dataHash;
        uint64 timestamp;
    }

    address public admin;
    mapping(address => Role) public roles;
    mapping(string => Land) private landRecords;
    mapping(string => Sale) private sales;
    mapping(string => AuditEntry[]) private auditTrail;
    mapping(string => mapping(address => bytes32)) private ownerWalletRef;

    event RoleAssigned(address indexed account, Role indexed role, address indexed changedBy);
    event LandRegistered(string indexed landId, string recordHash, bytes32 ownerRefHash, address indexed registrar);
    event SaleInitiated(string indexed landId, bytes32 indexed buyerRefHash, address indexed seller);
    event BuyerAccepted(string indexed landId, address indexed buyerWallet);
    event OwnerConsented(string indexed landId, address indexed ownerWallet);
    event RevenueConfirmed(string indexed landId, address indexed revenueOfficer);
    event SaleCompleted(string indexed landId, bytes32 indexed newOwnerRefHash, address indexed registrar);
    event SaleCancelled(string indexed landId, address indexed actor);
    event LienChanged(string indexed landId, bool active, address indexed bank);
    event DisputeChanged(string indexed landId, bool active, address indexed court);
    event LandFreezeChanged(string indexed landId, bool frozen, address indexed court);
    event RecordHashUpdated(string indexed landId, string recordHash, address indexed registrar);
    event AuditRecorded(string indexed landId, uint256 indexed index, bytes32 action, address actor, bytes32 dataHash);

    modifier onlyRole(Role role) {
        require(roles[msg.sender] == role, "Not authorized for role");
        _;
    }
    modifier landExists(string calldata landId) {
        require(landRecords[landId].exists, "Land not found");
        _;
    }

    constructor() {
        admin = msg.sender;
        roles[msg.sender] = Role.ADMIN;
        emit RoleAssigned(msg.sender, Role.ADMIN, msg.sender);
    }

    function assignRole(address account, Role role) external onlyRole(Role.ADMIN) {
        require(account != address(0), "Zero address");
        roles[account] = role;
        if (role == Role.ADMIN) admin = account;
        else if (account == admin && role != Role.ADMIN) admin = address(0);
        emit RoleAssigned(account, role, msg.sender);
    }

    function registerLand(string calldata landId, string calldata recordHash, bytes32 ownerRefHash, address ownerWallet)
        external onlyRole(Role.REGISTRAR)
    {
        require(bytes(landId).length > 0 && bytes(landId).length <= 96, "Invalid land ID");
        require(bytes(recordHash).length > 0 && bytes(recordHash).length <= 128, "Invalid record hash");
        require(ownerRefHash != bytes32(0), "Owner reference required");
        require(ownerWallet != address(0), "Owner wallet required");
        require(!landRecords[landId].exists, "Land already registered");
        landRecords[landId] = Land(recordHash, ownerRefHash, LandStatus.AVAILABLE, true, false, false, false, uint64(block.timestamp), uint64(block.timestamp));
        ownerWalletRef[landId][ownerWallet] = ownerRefHash;
        _record(landId, "LAND_REGISTERED", keccak256(abi.encode(recordHash, ownerRefHash, ownerWallet)));
        emit LandRegistered(landId, recordHash, ownerRefHash, msg.sender);
    }

    function updateRecordHash(string calldata landId, string calldata recordHash)
        external onlyRole(Role.REGISTRAR) landExists(landId)
    {
        require(bytes(recordHash).length > 0 && bytes(recordHash).length <= 128, "Invalid record hash");
        Land storage l = landRecords[landId];
        l.recordHash = recordHash;
        l.updatedAt = uint64(block.timestamp);
        _record(landId, "RECORD_HASH_UPDATED", keccak256(bytes(recordHash)));
        emit RecordHashUpdated(landId, recordHash, msg.sender);
    }

    /// @notice Seller (the current owner) opens a sale request for a pseudonymous buyer reference.
    function initiateSale(string calldata landId, bytes32 buyerRefHash, address buyerWallet)
        external landExists(landId)
    {
        Land storage l = landRecords[landId];
        require(l.ownerRefHash == _ownerRefForCaller(landId), "Caller is not current owner");
        _requireTransferable(l);
        require(buyerRefHash != bytes32(0) && buyerRefHash != l.ownerRefHash, "Invalid buyer reference");
        require(buyerWallet != address(0) && buyerWallet != msg.sender, "Invalid buyer wallet");
        Sale storage s = sales[landId];
        require(s.status == SaleStatus.NONE || s.status == SaleStatus.CANCELLED || s.status == SaleStatus.COMPLETED, "Sale already active");
        s.buyerRefHash = buyerRefHash;
        s.initiatedBy = msg.sender;
        s.expectedBuyerWallet = buyerWallet;
        s.buyerWallet = address(0);
        s.status = SaleStatus.INITIATED;
        s.createdAt = uint64(block.timestamp);
        s.updatedAt = uint64(block.timestamp);
        s.revenueConfirmed = false;
        l.status = LandStatus.SALE_PENDING;
        l.updatedAt = uint64(block.timestamp);
        _record(landId, "SALE_INITIATED", buyerRefHash);
        emit SaleInitiated(landId, buyerRefHash, msg.sender);
    }

    /// @notice The buyer wallet confirms that it is the wallet associated with the supplied buyer reference.
    /// @dev Buyer reference is an application-level salted hash; this function proves wallet consent, not legal identity.
    function acceptSale(string calldata landId, bytes32 buyerRefHash)
        external landExists(landId)
    {
        Sale storage s = sales[landId];
        require(s.status == SaleStatus.INITIATED, "Sale is not awaiting buyer");
        require(s.buyerRefHash == buyerRefHash, "Buyer reference mismatch");
        require(s.expectedBuyerWallet == msg.sender, "Not designated buyer wallet");
        require(roles[msg.sender] == Role.NONE, "Staff wallet cannot act as buyer");
        s.buyerWallet = msg.sender;
        s.status = SaleStatus.BUYER_ACCEPTED;
        s.updatedAt = uint64(block.timestamp);
        _record(landId, "BUYER_ACCEPTED", buyerRefHash);
        emit BuyerAccepted(landId, msg.sender);
    }

    /// @notice Current owner gives explicit on-chain consent after buyer acceptance.
    function consentToSale(string calldata landId) external landExists(landId) {
        Land storage l = landRecords[landId];
        Sale storage s = sales[landId];
        require(l.ownerRefHash == _ownerRefForCaller(landId), "Caller is not current owner");
        require(s.status == SaleStatus.BUYER_ACCEPTED, "Buyer must accept first");
        _requireTransferable(l);
        s.status = SaleStatus.OWNER_CONSENTED;
        s.updatedAt = uint64(block.timestamp);
        _record(landId, "OWNER_CONSENTED", s.buyerRefHash);
        emit OwnerConsented(landId, msg.sender);
    }

    /// @notice Revenue officer confirms required government dues/stamp duty were paid off-chain.
    function confirmRevenue(string calldata landId, bytes32 paymentReferenceHash)
        external onlyRole(Role.REVENUE) landExists(landId)
    {
        Sale storage s = sales[landId];
        require(s.status == SaleStatus.OWNER_CONSENTED, "Owner consent required");
        require(paymentReferenceHash != bytes32(0), "Payment reference required");
        s.revenueConfirmed = true;
        s.status = SaleStatus.READY_FOR_REGISTRAR;
        s.updatedAt = uint64(block.timestamp);
        _record(landId, "REVENUE_CONFIRMED", paymentReferenceHash);
        emit RevenueConfirmed(landId, msg.sender);
    }

    /// @notice Registrar finalizes transfer after all parties' on-chain actions.
    function finalizeSale(string calldata landId) external onlyRole(Role.REGISTRAR) landExists(landId) {
        Land storage l = landRecords[landId];
        Sale storage s = sales[landId];
        require(s.status == SaleStatus.READY_FOR_REGISTRAR && s.revenueConfirmed, "Sale approvals incomplete");
        _requireTransferable(l);
        require(s.buyerWallet != address(0), "Buyer wallet missing");
        delete ownerWalletRef[landId][s.initiatedBy];
        l.ownerRefHash = s.buyerRefHash;
        ownerWalletRef[landId][s.buyerWallet] = s.buyerRefHash;
        l.status = LandStatus.AVAILABLE;
        l.updatedAt = uint64(block.timestamp);
        s.status = SaleStatus.COMPLETED;
        s.updatedAt = uint64(block.timestamp);
        _record(landId, "OWNERSHIP_TRANSFERRED", s.buyerRefHash);
        emit SaleCompleted(landId, s.buyerRefHash, msg.sender);
    }

    function cancelSale(string calldata landId) external landExists(landId) {
        Land storage l = landRecords[landId];
        Sale storage s = sales[landId];
        require(msg.sender == s.initiatedBy || roles[msg.sender] == Role.COURT, "Not permitted to cancel sale");
        require(s.status != SaleStatus.NONE && s.status != SaleStatus.COMPLETED && s.status != SaleStatus.CANCELLED, "No active sale");
        s.status = SaleStatus.CANCELLED;
        s.updatedAt = uint64(block.timestamp);
        l.status = _derivedStatus(landId, l);
        l.updatedAt = uint64(block.timestamp);
        _record(landId, "SALE_CANCELLED", bytes32(0));
        emit SaleCancelled(landId, msg.sender);
    }

    function setLien(string calldata landId, bool active) external onlyRole(Role.BANK) landExists(landId) {
        Land storage l = landRecords[landId];
        require(!active || sales[landId].status == SaleStatus.NONE || sales[landId].status == SaleStatus.CANCELLED || sales[landId].status == SaleStatus.COMPLETED, "Cancel active sale first");
        l.lienActive = active;
        l.status = _derivedStatus(landId, l);
        l.updatedAt = uint64(block.timestamp);
        _record(landId, active ? "LIEN_CREATED" : "LIEN_RELEASED", bytes32(0));
        emit LienChanged(landId, active, msg.sender);
    }

    function setDispute(string calldata landId, bool active) external onlyRole(Role.COURT) landExists(landId) {
        Land storage l = landRecords[landId];
        l.disputeActive = active;
        if (active) {
            Sale storage s = sales[landId];
            if (s.status != SaleStatus.NONE && s.status != SaleStatus.COMPLETED && s.status != SaleStatus.CANCELLED) {
                s.status = SaleStatus.CANCELLED;
                s.updatedAt = uint64(block.timestamp);
                emit SaleCancelled(landId, msg.sender);
            }
        }
        l.status = _derivedStatus(landId, l);
        l.updatedAt = uint64(block.timestamp);
        _record(landId, active ? "DISPUTE_FLAGGED" : "DISPUTE_CLEARED", bytes32(0));
        emit DisputeChanged(landId, active, msg.sender);
    }

    function setFrozen(string calldata landId, bool frozen) external onlyRole(Role.COURT) landExists(landId) {
        Land storage l = landRecords[landId];
        l.frozen = frozen;
        l.status = _derivedStatus(landId, l);
        l.updatedAt = uint64(block.timestamp);
        _record(landId, frozen ? "LAND_FROZEN" : "LAND_UNFROZEN", bytes32(0));
        emit LandFreezeChanged(landId, frozen, msg.sender);
    }

    function getLand(string calldata landId) external view landExists(landId) returns (
        string memory recordHash, bytes32 ownerRefHash, LandStatus status,
        bool lienActive, bool disputeActive, bool frozen, uint64 registeredAt, uint64 updatedAt
    ) {
        Land memory l = landRecords[landId];
        return (l.recordHash, l.ownerRefHash, l.status, l.lienActive, l.disputeActive, l.frozen, l.registeredAt, l.updatedAt);
    }

    function getSale(string calldata landId) external view returns (
        bytes32 buyerRefHash, address initiatedBy, address expectedBuyerWallet, address buyerWallet, SaleStatus status,
        uint64 createdAt, uint64 updatedAt, bool revenueConfirmed
    ) {
        Sale memory s = sales[landId];
        return (s.buyerRefHash, s.initiatedBy, s.expectedBuyerWallet, s.buyerWallet, s.status, s.createdAt, s.updatedAt, s.revenueConfirmed);
    }

    function getAuditCount(string calldata landId) external view returns (uint256) { return auditTrail[landId].length; }

    function getAuditEntry(string calldata landId, uint256 index) external view returns (AuditEntry memory) {
        require(index < auditTrail[landId].length, "Audit index out of range");
        return auditTrail[landId][index];
    }

    function _ownerRefForCaller(string memory landId) private view returns (bytes32) {
        return ownerWalletRef[landId][msg.sender];
    }

    function _requireTransferable(Land storage l) private view {
        require(!l.lienActive, "Active lien blocks transfer");
        require(!l.disputeActive, "Dispute blocks transfer");
        require(!l.frozen, "Land is frozen");
    }

    function _derivedStatus(string memory landId, Land storage l) private view returns (LandStatus) {
        if (l.frozen) return LandStatus.FROZEN;
        if (l.disputeActive) return LandStatus.DISPUTED;
        if (l.lienActive) return LandStatus.MORTGAGED;
        SaleStatus ss = sales[landId].status;
        if (ss == SaleStatus.INITIATED || ss == SaleStatus.BUYER_ACCEPTED || ss == SaleStatus.OWNER_CONSENTED || ss == SaleStatus.READY_FOR_REGISTRAR) return LandStatus.SALE_PENDING;
        return LandStatus.AVAILABLE;
    }

    function _record(string memory landId, string memory action, bytes32 dataHash) private {
        bytes32 actionHash = keccak256(bytes(action));
        uint256 index = auditTrail[landId].length;
        auditTrail[landId].push(AuditEntry(actionHash, msg.sender, dataHash, uint64(block.timestamp)));
        emit AuditRecorded(landId, index, actionHash, msg.sender, dataHash);
    }
}
