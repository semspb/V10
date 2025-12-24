// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/**
 * @title ReferralDistributionV10 - С ФУНКЦИЯМИ СТАТИСТИКИ
 * @notice V10: V9 + функции для просмотра статистики рефералов
 * 
 * НОВОЕ В V10:
 * - Функция getMyReferralLevels() - все уровни
 * - Функция getReferralsAtLevel() - конкретный уровень
 * - Функция getTotalReferrals() - всего рефералов
 * - Функция getUserStatistics() - полная статистика
 * - Структура UserStats для удобства
 */

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract ReferralDistributionV10 {
    // ============ ОСНОВНЫЕ ПЕРЕМЕННЫЕ ============
    
    address public owner;
    address public usdtToken;
    
    uint256 public paymentAmount = 110 * 10**6;
    uint256 public fixedCommission = 10 * 10**6;
    
    uint256 public constant ACTIVITY_DAYS = 110;
    uint256 public constant ACTIVITY_SECONDS = ACTIVITY_DAYS * 1 days;
    
    // ============ УПРАВЛЯЕМЫЕ ТЕКСТЫ ============
    
    string public offer;
    string public instructions;
    
    // ============ ОТСЛЕЖИВАНИЕ ============
    
    mapping(address => address) public referrers;
    mapping(address => uint256) public balances;
    mapping(address => uint256) public activeUntil;
    
    // ============ СТАТИСТИКА (НОВОЕ В V10) ============
    
    mapping(address => uint256[6]) public referralCounts;
    // referralCounts[user][0] = L1 (прямые рефералы)
    // referralCounts[user][1] = L2
    // ... и т.д. до L6
    
    // ============ СТРУКТУРА СТАТИСТИКИ (НОВОЕ В V10) ============
    
    struct UserStats {
        address userAddress;
        uint256[6] referralCounts;
        uint256 totalReferrals;
        uint256 balance;
        bool isActive;
        uint256 remainingActiveDays;
        address referrer;
    }
    
    // ============ СОБЫТИЯ ============
    
    event PaymentReceived(
        address indexed payer,
        address indexed referrer,
        uint256 amount,
        uint256 timestamp
    );
    
    event RewardDistributed(
        address indexed recipient,
        uint256 amount,
        uint8 level,
        uint256 timestamp
    );
    
    event ActivityUpdated(
        address indexed user,
        uint256 oldActiveUntil,
        uint256 newActiveUntil,
        bool wasActive,
        uint256 timestamp
    );
    
    event BonusPassedUp(
        address indexed originalTarget,
        address indexed activeTarget,
        uint256 amount,
        uint8 level,
        uint256 timestamp
    );
    
    event OfferUpdated(
        string newOffer,
        address indexed updatedBy,
        uint256 timestamp
    );
    
    event InstructionsUpdated(
        string newInstructions,
        address indexed updatedBy,
        uint256 timestamp
    );
    
    event OwnerWithdraw(
        address indexed owner,
        uint256 amount,
        uint256 timestamp
    );
    
    event UserWithdraw(
        address indexed user,
        uint256 amount,
        uint256 timestamp
    );
    
    // ============ МОДИФИКАТОР ============
    
    modifier onlyOwner() {
        require(msg.sender == owner, "Only owner can call this");
        _;
    }
    
    // ============ КОНСТРУКТОР ============
    
    constructor(
        address _usdtToken,
        string memory _initialOffer,
        string memory _initialInstructions
    ) {
        owner = msg.sender;
        usdtToken = _usdtToken;
        offer = _initialOffer;
        instructions = _initialInstructions;
    }
    
    // ============ ФУНКЦИИ ДЛЯ ТЕКСТОВ ============
    
    function setOffer(string memory _newOffer) external onlyOwner {
        require(bytes(_newOffer).length > 0, "Offer cannot be empty");
        offer = _newOffer;
        emit OfferUpdated(_newOffer, msg.sender, block.timestamp);
    }
    
    function setInstructions(string memory _newInstructions) external onlyOwner {
        require(bytes(_newInstructions).length > 0, "Instructions cannot be empty");
        instructions = _newInstructions;
        emit InstructionsUpdated(_newInstructions, msg.sender, block.timestamp);
    }
    
    function getOffer() external view returns (string memory) {
        return offer;
    }
    
    function getInstructions() external view returns (string memory) {
        return instructions;
    }
    
    // ============ ФУНКЦИИ КЛАЙМА ДЛЯ ОВНЕРА ============
    
    function ownerWithdraw() external onlyOwner {
        uint256 amount = balances[owner];
        require(amount > 0, "No balance to withdraw");
        
        balances[owner] = 0;
        IERC20(usdtToken).transfer(owner, amount);
        
        emit OwnerWithdraw(owner, amount, block.timestamp);
    }
    
    function ownerWithdrawAmount(uint256 _amount) external onlyOwner {
        require(_amount > 0, "Amount must be > 0");
        require(balances[owner] >= _amount, "Insufficient balance");
        
        balances[owner] -= _amount;
        IERC20(usdtToken).transfer(owner, _amount);
        
        emit OwnerWithdraw(owner, _amount, block.timestamp);
    }
    
    function getOwnerBalance() external view returns (uint256) {
        return balances[owner];
    }
    
    function emergencyWithdraw(uint256 _amount) external onlyOwner {
        require(_amount > 0, "Amount must be > 0");
        IERC20(usdtToken).transfer(owner, _amount);
    }
    
    // ============ ФУНКЦИИ СТАТИСТИКИ (НОВОЕ В V10) ============
    
    /**
     * @notice Получить количество рефералов на ВСЕХ уровнях
     * @param _user Адрес пользователя
     * @return Массив [L1, L2, L3, L4, L5, L6]
     * 
     * Пример: [21, 12, 12, 22, 23, 0]
     */
    function getMyReferralLevels(address _user) external view 
        returns (uint256[6] memory) 
    {
        return referralCounts[_user];
    }
    
    /**
     * @notice Получить количество рефералов на конкретном уровне
     * @param _user Адрес пользователя
     * @param _level Уровень (1-6)
     * @return count Количество рефералов
     */
    function getReferralsAtLevel(address _user, uint8 _level) external view 
        returns (uint256) 
    {
        require(_level >= 1 && _level <= 6, "Level must be 1-6");
        return referralCounts[_user][_level - 1];
    }
    
    /**
     * @notice Получить общее количество рефералов
     * @param _user Адрес пользователя
     * @return total Сумма всех рефералов
     */
    function getTotalReferrals(address _user) external view 
        returns (uint256 total) 
    {
        uint256[6] memory counts = referralCounts[_user];
        
        for (uint8 i = 0; i < 6; i++) {
            total += counts[i];
        }
        
        return total;
    }
    
    /**
     * @notice Получить ПОЛНУЮ статистику пользователя
     * @param _user Адрес пользователя
     * @return stats Вся информация о пользователе
     */
    function getUserStatistics(address _user) external view 
        returns (UserStats memory stats) 
    {
        uint256[6] memory counts = referralCounts[_user];
        uint256 total = 0;
        
        for (uint8 i = 0; i < 6; i++) {
            total += counts[i];
        }
        
        return UserStats({
            userAddress: _user,
            referralCounts: counts,
            totalReferrals: total,
            balance: balances[_user],
            isActive: isActive(_user),
            remainingActiveDays: getRemainingActiveDays(_user),
            referrer: referrers[_user]
        });
    }
    
    /**
     * @notice Обновить счетчики рефералов (внутренняя функция)
     * @dev Вызывается при регистрации новых рефералов
     */
    function _updateReferralCounts(address _startReferrer) internal {
        address current = _startReferrer;
        
        for (uint8 level = 0; level < 6; level++) {
            if (current == address(0)) {
                break;
            }
            
            referralCounts[current][level]++;
            current = referrers[current];
        }
    }
    
    // ============ ОСНОВНЫЕ ФУНКЦИИ ============
    
    /**
     * @notice Отправить платеж 110 USDT
     * @param _referrer Адрес реферера (L1)
     */
    function sendPaymentWithReferrer(address _referrer) external {
        require(_referrer != msg.sender, "Cannot refer yourself");
        require(_referrer != address(0), "Invalid referrer");
        
        // РЕГИСТРАЦИЯ РЕФЕРЕРА И ОБНОВЛЕНИЕ СЧЕТЧИКОВ (НОВОЕ В V10)
        if (referrers[msg.sender] == address(0)) {
            referrers[msg.sender] = _referrer;
            _updateReferralCounts(_referrer);
        }
        
        IERC20(usdtToken).transferFrom(msg.sender, address(this), paymentAmount);
        
        uint256 oldActiveUntil = activeUntil[msg.sender];
        bool wasActive = isActive(msg.sender);
        uint256 newActiveUntil;
        
        if (wasActive) {
            newActiveUntil = activeUntil[msg.sender] + ACTIVITY_SECONDS;
        } else {
            newActiveUntil = block.timestamp + ACTIVITY_SECONDS;
        }
        
        activeUntil[msg.sender] = newActiveUntil;
        emit ActivityUpdated(msg.sender, oldActiveUntil, newActiveUntil, wasActive, block.timestamp);
        
        _distributeRewards(_referrer);
        
        emit PaymentReceived(msg.sender, _referrer, paymentAmount, block.timestamp);
    }
    
    // ============ АКТИВНОСТЬ ============
    
    function isActive(address _user) public view returns (bool) {
        return block.timestamp < activeUntil[_user];
    }
    
    function getActiveUntil(address _user) public view returns (uint256) {
        return activeUntil[_user];
    }
    
    function getRemainingActiveDays(address _user) public view returns (uint256) {
        if (!isActive(_user)) {
            return 0;
        }
        return (activeUntil[_user] - block.timestamp) / 1 days;
    }
    
    // ============ ПОИСК АКТИВНОГО ============
    
    function findFirstActiveReferrerUp(address _user) internal view returns (address) {
        address current = referrers[_user];
        
        for (uint256 i = 0; i < 20; i++) {
            if (current == address(0)) {
                return address(0);
            }
            
            if (isActive(current)) {
                return current;
            }
            
            current = referrers[current];
        }
        
        return address(0);
    }
    
    // ============ РАСПРЕДЕЛЕНИЕ ============
    
    function _distributeRewards(address _level1) internal {
        balances[owner] += fixedCommission;
        emit RewardDistributed(owner, fixedCommission, 0, block.timestamp);
        
        uint256 refereeFunds = paymentAmount - fixedCommission;
        
        _processLevel(_level1, (refereeFunds * 50) / 100, 1);
        
        address level2 = referrers[_level1];
        if (level2 != address(0) && level2 != _level1) {
            _processLevel(level2, (refereeFunds * 10) / 100, 2);
            
            address level3 = referrers[level2];
            if (level3 != address(0) && level3 != level2) {
                _processLevel(level3, (refereeFunds * 10) / 100, 3);
                
                address level4 = referrers[level3];
                if (level4 != address(0) && level4 != level3) {
                    _processLevel(level4, (refereeFunds * 10) / 100, 4);
                    
                    address level5 = referrers[level4];
                    if (level5 != address(0) && level5 != level4) {
                        _processLevel(level5, (refereeFunds * 10) / 100, 5);
                        
                        address level6 = referrers[level5];
                        if (level6 != address(0) && level6 != level5) {
                            _processLevel(level6, (refereeFunds * 10) / 100, 6);
                        }
                    }
                }
            }
        }
    }
    
    function _processLevel(address _target, uint256 _amount, uint8 _level) internal {
        if (isActive(_target)) {
            balances[_target] += _amount;
            emit RewardDistributed(_target, _amount, _level, block.timestamp);
        } else {
            address activeUp = findFirstActiveReferrerUp(_target);
            
            if (activeUp != address(0)) {
                balances[activeUp] += _amount;
                emit BonusPassedUp(_target, activeUp, _amount, _level, block.timestamp);
            } else {
                balances[owner] += _amount;
            }
        }
    }
    
    function withdraw() external {
        uint256 amount = balances[msg.sender];
        require(amount > 0, "No balance");
        
        balances[msg.sender] = 0;
        IERC20(usdtToken).transfer(msg.sender, amount);
        
        emit UserWithdraw(msg.sender, amount, block.timestamp);
    }
    
    // ============ VIEW ФУНКЦИИ ============
    
    function getUserInfo(address _user) external view returns (
        address referrer,
        uint256 balance,
        bool active,
        uint256 activeUntilTime,
        uint256 remainingDays
    ) {
        return (
            referrers[_user],
            balances[_user],
            isActive(_user),
            activeUntil[_user],
            getRemainingActiveDays(_user)
        );
    }
    
    function getSettings() external view returns (
        uint256 payment,
        uint256 commission,
        uint256 refereeFunds,
        uint256 activityDays
    ) {
        return (
            paymentAmount,
            fixedCommission,
            paymentAmount - fixedCommission,
            ACTIVITY_DAYS
        );
    }
    
    function getBalance(address _user) external view returns (uint256) {
        return balances[_user];
    }
    
    function getReferrer(address _user) external view returns (address) {
        return referrers[_user];
    }
    
    function getContractBalance() external view returns (uint256) {
        return IERC20(usdtToken).balanceOf(address(this));
    }
    
    // ============ АДМИНИСТРАТОРСКИЕ ФУНКЦИИ ============
    
    function setPaymentAmount(uint256 _newAmount) external onlyOwner {
        require(_newAmount > fixedCommission, "Payment > commission");
        paymentAmount = _newAmount;
    }
}
